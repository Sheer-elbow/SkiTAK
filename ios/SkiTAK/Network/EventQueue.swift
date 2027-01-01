import Foundation
import SQLite3

/// Store-and-forward queue for CoT events.
///
/// Every event goes through here, and leaves only once it has been handed to
/// a live connection, so nothing is lost if the signal or the app goes away.
///
///   - An SOS, or the cancelling of one, goes first and is never dropped.
///   - Messages and shared points go next, and aren't dropped either.
///   - Positions go newest first, so that the group sees where someone is now
///     before where they have been. More than `maxPositionEvents` of them, about
///     three hours of constant movement, are thinned out to every other one, so
///     a whole day without signal keeps its shape.
///   - The queue is saved to disk, so it survives a force-quit or crash.
final class EventQueue {

    struct QueuedEvent: Codable, Identifiable {
        let id: UUID
        let xml: String
        let kind: Kind

        /// Sent ahead of positions and never dropped to save space
        var isUrgent: Bool { kind != .position }
    }

    enum Kind: String, Codable {
        case position, sos, sosCancel, shared
    }

    private let maxPositionEvents: Int
    private var events: [QueuedEvent] = []
    private let lock = NSLock()
    /// The copy on disk. Nothing else depends on it, so a full disk can't stop an SOS.
    private var database: OpaquePointer?

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    init(maxPositionEvents: Int = 10_000, directory: URL = EventQueue.defaultDirectory) {
        self.maxPositionEvents = maxPositionEvents
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        sqlite3_open(directory.appendingPathComponent("cot-queue.sqlite").path, &database)
        sqlite3_busy_timeout(database, 1000)
        run("CREATE TABLE IF NOT EXISTS events (id TEXT PRIMARY KEY, kind TEXT, xml TEXT)")
        events = run("SELECT id, kind, xml FROM events ORDER BY rowid").compactMap { row in
            guard let id = UUID(uuidString: row[0]), let kind = Kind(rawValue: row[1]) else { return nil }
            return QueuedEvent(id: id, xml: row[2], kind: kind)
        }

        // Up to version 0.3.0 the queue was one file, rewritten for each event
        let oldFile = directory.appendingPathComponent("cot-queue.json")
        if let data = try? Data(contentsOf: oldFile),
           let saved = try? JSONDecoder().decode([QueuedEvent].self, from: data) {
            saved.filter { old in !events.contains { $0.id == old.id } }.forEach(add)
            if run("SELECT id FROM events").count == events.count {  // all safely over
                try? FileManager.default.removeItem(at: oldFile)
            }
        }
    }

    deinit { sqlite3_close(database) }

    var count: Int { lock.withLock { events.count } }
    var sos: QueuedEvent? { lock.withLock { events.first { $0.kind == .sos } } }
    var hasSOS: Bool { sos != nil }
    var hasUrgent: Bool { lock.withLock { events.contains(where: \.isUrgent) } }

    func enqueue(xml: String, kind: Kind = .position) {
        lock.withLock {
            // An SOS that was cancelled before it went must never go out, and a
            // newer one takes its place
            if kind == .sosCancel || kind == .sos { drop { $0.kind == .sos } }
            add(QueuedEvent(id: UUID(), xml: xml, kind: kind))
            if events.filter({ !$0.isUrgent }).count > maxPositionEvents {
                var isEven = true  // so the first and the newest both stay
                drop { event in
                    guard !event.isUrgent else { return false }
                    isEven.toggle()
                    return isEven
                }
            }
        }
    }

    /// The next event to send, other than one that is waiting for the server's
    /// answer. It stays queued until `remove` confirms it went.
    func next(except waiting: UUID? = nil) -> QueuedEvent? {
        lock.withLock {
            let ready = events.lazy.filter { $0.id != waiting }
            return ready.first { $0.kind == .sos || $0.kind == .sosCancel }
                ?? ready.first(where: \.isUrgent) ?? ready.last
        }
    }

    func remove(_ id: UUID) {
        lock.withLock { drop { $0.id == id } }
    }

    func removeAll() {
        lock.withLock { drop { _ in true } }
    }

    // MARK: - In memory and on disk together

    private func add(_ event: QueuedEvent) {
        events.append(event)
        run("INSERT INTO events VALUES (?, ?, ?)", [event.id.uuidString, event.kind.rawValue, event.xml])
    }

    private func drop(where isUnwanted: (QueuedEvent) -> Bool) {
        var dropped: [QueuedEvent] = []
        events.removeAll { event in
            guard isUnwanted(event) else { return false }
            dropped.append(event)
            return true
        }
        guard !dropped.isEmpty else { return }
        run("BEGIN")
        for event in dropped { run("DELETE FROM events WHERE id = ?", [event.id.uuidString]) }
        run("COMMIT")
    }

    @discardableResult
    private func run(_ sql: String, _ values: [String] = []) -> [[String]] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)  // SQLITE_TRANSIENT
        for (index, value) in values.enumerated() {
            sqlite3_bind_text(statement, Int32(index + 1), value, -1, copied)
        }
        var rows: [[String]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
            })
        }
        return rows
    }
}

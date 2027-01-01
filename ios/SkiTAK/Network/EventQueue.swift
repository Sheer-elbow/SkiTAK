import Foundation

/// Store-and-forward queue for CoT events.
///
/// Every event goes through here, and leaves only once it has been handed to
/// a live connection, so nothing is lost if the signal or the app goes away.
///
///   - An SOS, or the cancelling of one, goes first and is never dropped.
///   - Messages and shared points go next, and aren't dropped either.
///   - Positions go oldest first and are capped at `maxPositionEvents`;
///     beyond that the oldest are dropped.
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
    private let fileURL: URL

    static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    init(maxPositionEvents: Int = 500, directory: URL = EventQueue.defaultDirectory) {
        self.maxPositionEvents = maxPositionEvents
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("cot-queue.json")
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([QueuedEvent].self, from: data) {
            events = saved
        }
    }

    var count: Int { lock.withLock { events.count } }
    var hasSOS: Bool { lock.withLock { events.contains { $0.kind == .sos } } }
    var hasUrgent: Bool { lock.withLock { events.contains(where: \.isUrgent) } }

    func enqueue(xml: String, kind: Kind = .position) {
        lock.withLock {
            // An SOS that was cancelled before it went must never go out
            if kind == .sosCancel { events.removeAll { $0.kind == .sos } }
            events.append(QueuedEvent(id: UUID(), xml: xml, kind: kind))
            var excess = events.filter { !$0.isUrgent }.count - maxPositionEvents
            events.removeAll { event in
                guard excess > 0, !event.isUrgent else { return false }
                excess -= 1
                return true
            }
            save()
        }
    }

    /// The next event to send. It stays queued until `remove` confirms it went.
    func next() -> QueuedEvent? {
        lock.withLock {
            events.first { $0.kind == .sos || $0.kind == .sosCancel }
                ?? events.first(where: \.isUrgent) ?? events.first
        }
    }

    func remove(_ id: UUID) {
        lock.withLock {
            events.removeAll { $0.id == id }
            save()
        }
    }

    func removeAll() {
        lock.withLock {
            events = []
            save()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(events) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

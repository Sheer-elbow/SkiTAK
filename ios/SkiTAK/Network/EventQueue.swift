import Foundation

/// Store-and-forward queue for CoT events.
///
/// Every event goes through here, and leaves only once it has been handed to
/// a live connection, so nothing is lost if the signal or the app goes away.
///
///   - SOS events go first and are never dropped.
///   - Positions go oldest first and are capped at `maxPositionEvents`;
///     beyond that the oldest are dropped.
///   - The queue is saved to disk, so it survives a force-quit or crash.
final class EventQueue {

    struct QueuedEvent: Codable, Identifiable {
        let id: UUID
        let xml: String
        let isEmergency: Bool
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
    var hasEmergency: Bool { lock.withLock { events.contains(where: \.isEmergency) } }

    func enqueue(xml: String, isEmergency: Bool = false) {
        lock.withLock {
            events.append(QueuedEvent(id: UUID(), xml: xml, isEmergency: isEmergency))
            var excess = events.filter { !$0.isEmergency }.count - maxPositionEvents
            events.removeAll { event in
                guard excess > 0, !event.isEmergency else { return false }
                excess -= 1
                return true
            }
            save()
        }
    }

    /// The next event to send. It stays queued until `remove` confirms it went.
    func next() -> QueuedEvent? {
        lock.withLock { events.first(where: \.isEmergency) ?? events.first }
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

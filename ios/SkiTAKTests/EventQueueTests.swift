import XCTest
@testable import SkiTAK

final class EventQueueTests: XCTestCase {

    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func drain(_ queue: EventQueue) -> [String] {
        var sent: [String] = []
        while let event = queue.next() {
            sent.append(event.xml)
            queue.remove(event.id)
        }
        return sent
    }

    func testNewestPositionFirstWithSOSThenMessagesAhead() {
        let queue = EventQueue(directory: directory)
        queue.enqueue(xml: "1")
        queue.enqueue(xml: "2")
        queue.enqueue(xml: "message 1", kind: .shared)
        queue.enqueue(xml: "message 2", kind: .shared)
        queue.enqueue(xml: "SOS", kind: .sos)
        queue.enqueue(xml: "3")
        XCTAssertEqual(drain(queue), ["SOS", "message 1", "message 2", "3", "2", "1"])
    }

    func testAFailedSendKeepsItsPlace() {
        let queue = EventQueue(directory: directory)
        queue.enqueue(xml: "1")
        queue.enqueue(xml: "2")
        _ = queue.next()  // sent, but never confirmed
        XCTAssertEqual(drain(queue), ["2", "1"])
    }

    func testTooManyPositionsAreThinnedOutButNeverAnSOS() {
        let queue = EventQueue(maxPositionEvents: 4, directory: directory)
        queue.enqueue(xml: "SOS", kind: .sos)
        for n in 1...5 { queue.enqueue(xml: "\(n)") }
        XCTAssertEqual(queue.count, 4)
        XCTAssertEqual(drain(EventQueue(directory: directory)), ["SOS", "5", "3", "1"])
    }

    /// Nearly three times as many as fit, as in eight hours of constant movement
    func testAWholeDayKeepsItsStartAndEnd() {
        let queue = EventQueue(maxPositionEvents: 100, directory: directory)
        for n in 1...288 { queue.enqueue(xml: "\(n)") }
        let kept = drain(queue).compactMap(Int.init)
        XCTAssertEqual(kept.first, 288)
        XCTAssertEqual(kept.last, 1)
        XCTAssertEqual(kept, kept.sorted(by: >))
        XCTAssertLessThanOrEqual(kept.count, 100)
    }

    func testAnSOSThatWaitsForItsAnswerHoldsNothingUp() {
        let queue = EventQueue(directory: directory)
        queue.enqueue(xml: "old SOS", kind: .sos)
        queue.enqueue(xml: "SOS", kind: .sos)
        queue.enqueue(xml: "1")
        let sos = queue.next()
        XCTAssertEqual(sos?.xml, "SOS")
        XCTAssertEqual(queue.next(except: sos?.id)?.xml, "1")
        XCTAssertEqual(drain(queue), ["SOS", "1"])
    }

    func testSurvivesRestart() {
        EventQueue(directory: directory).enqueue(xml: "SOS", kind: .sos)
        let reopened = EventQueue(directory: directory)
        XCTAssertTrue(reopened.hasSOS)
        XCTAssertEqual(drain(reopened), ["SOS"])
    }

    func testSendsWhatAnOlderVersionHadSaved() throws {
        let saved = [EventQueue.QueuedEvent(id: UUID(), xml: "SOS", kind: .sos)]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("cot-queue.json")
        try JSONEncoder().encode(saved).write(to: file)
        XCTAssertEqual(drain(EventQueue(directory: directory)), ["SOS"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(EventQueue(directory: directory).count, 0)
    }

    func testKeepsTheOlderVersionsFileUntilItIsSafelyOver() throws {
        // A folder in the database's place, so it can't be opened
        let inTheWay = directory.appendingPathComponent("cot-queue.sqlite")
        try FileManager.default.createDirectory(at: inTheWay, withIntermediateDirectories: true)
        let saved = [EventQueue.QueuedEvent(id: UUID(), xml: "SOS", kind: .sos)]
        try JSONEncoder().encode(saved).write(to: directory.appendingPathComponent("cot-queue.json"))
        XCTAssertEqual(EventQueue(directory: directory).next()?.xml, "SOS")
        try FileManager.default.removeItem(at: inTheWay)
        XCTAssertEqual(drain(EventQueue(directory: directory)), ["SOS"])
    }

    func testCancellingWithdrawsAnUnsentSOS() {
        let queue = EventQueue(directory: directory)
        queue.enqueue(xml: "1")
        queue.enqueue(xml: "SOS", kind: .sos)
        queue.enqueue(xml: "cancel", kind: .sosCancel)
        XCTAssertFalse(queue.hasSOS)
        XCTAssertTrue(queue.hasUrgent)
        XCTAssertEqual(drain(queue), ["cancel", "1"])
    }
}

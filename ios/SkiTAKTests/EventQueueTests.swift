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

    func testOldestFirstWithSOSThenMessagesAhead() {
        let queue = EventQueue(directory: directory)
        queue.enqueue(xml: "1")
        queue.enqueue(xml: "2")
        queue.enqueue(xml: "message", kind: .shared)
        queue.enqueue(xml: "SOS", kind: .sos)
        queue.enqueue(xml: "3")
        XCTAssertEqual(drain(queue), ["SOS", "message", "1", "2", "3"])
    }

    func testAFailedSendKeepsItsPlace() {
        let queue = EventQueue(directory: directory)
        queue.enqueue(xml: "1")
        queue.enqueue(xml: "2")
        _ = queue.next()  // sent, but never confirmed
        XCTAssertEqual(drain(queue), ["1", "2"])
    }

    func testCapDropsOldestPositionsButNeverSOS() {
        let queue = EventQueue(maxPositionEvents: 2, directory: directory)
        queue.enqueue(xml: "SOS", kind: .sos)
        for n in 1...4 { queue.enqueue(xml: "\(n)") }
        XCTAssertEqual(drain(queue), ["SOS", "3", "4"])
    }

    func testSurvivesRestart() {
        EventQueue(directory: directory).enqueue(xml: "SOS", kind: .sos)
        let reopened = EventQueue(directory: directory)
        XCTAssertTrue(reopened.hasSOS)
        XCTAssertEqual(drain(reopened), ["SOS"])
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

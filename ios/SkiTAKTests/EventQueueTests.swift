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

    func testOldestFirstWithSOSAhead() {
        let queue = EventQueue(directory: directory)
        queue.enqueue(xml: "1")
        queue.enqueue(xml: "2")
        queue.enqueue(xml: "SOS", isEmergency: true)
        queue.enqueue(xml: "3")
        XCTAssertEqual(drain(queue), ["SOS", "1", "2", "3"])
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
        queue.enqueue(xml: "SOS", isEmergency: true)
        for n in 1...4 { queue.enqueue(xml: "\(n)") }
        XCTAssertEqual(drain(queue), ["SOS", "3", "4"])
    }

    func testSurvivesRestart() {
        EventQueue(directory: directory).enqueue(xml: "SOS", isEmergency: true)
        let reopened = EventQueue(directory: directory)
        XCTAssertTrue(reopened.hasEmergency)
        XCTAssertEqual(drain(reopened), ["SOS"])
    }
}

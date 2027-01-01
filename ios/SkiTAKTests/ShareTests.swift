import CoreLocation
import XCTest
@testable import SkiTAK

final class ShareTests: XCTestCase {

    private let family = ShareStore.Team(id: "skitak-1", name: "Family")
    private var directory: URL!
    private var store: ShareStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = ShareStore(directory: directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func event(_ uid: String, _ type: String, _ detail: String, age: TimeInterval = 0) -> String {
        let time = ISO8601DateFormatter().string(from: Date().addingTimeInterval(-age))
        return "<event uid=\"\(uid)\" type=\"\(type)\" time=\"\(time)\" stale=\"\(time)\">"
            + "<point lat=\"45.45\" lon=\"6.9\"/><detail>\(detail)</detail></event>"
    }

    /// As iTAK writes one
    private func message(_ uid: String, _ text: String, extra: String = "", age: TimeInterval = 0) -> String {
        event(uid, "b-t-f", "<__chat chatroom=\"All Chat Rooms\" senderCallsign=\"Maya\">"
            + "<chatgrp uid0=\"MAYA\" uid1=\"All Chat Rooms\"/></__chat>"
            + "<link uid=\"MAYA\" relation=\"p-p\"/><remarks>\(text)</remarks>\(extra)", age: age)
    }

    private func point(_ uid: String, _ name: String) -> String {
        event(uid, "b-m-p-s-m", "<contact callsign=\"\(name)\"/><link uid=\"MAYA\" parent_callsign=\"Maya\"/>")
    }

    private func catchUp(_ detail: String) -> String {
        event("skitak-teams", CoTBuilder.syncType, detail)
    }

    func testShowsAMessageOnceAndNotifiesOnce() {
        var notified: [String] = []
        store.onNew = { notified.append($0.text) }
        store.receive(message("1", "Lunch &amp; &lt;b&gt;"))
        store.receive(message("1", "Changed"))
        store.receive(message("2", "Yesterday", age: 24 * 60 * 60))
        XCTAssertEqual(store.messages.map(\.text), ["Yesterday", "Lunch & <b>"])
        XCTAssertEqual(store.messages.last?.sender, "Maya")
        XCTAssertEqual(notified, ["Lunch & <b>"])
        XCTAssertEqual(store.unreadCount, 2)
        store.isShowingChat = true
        XCTAssertEqual(store.unreadCount, 0)
    }

    func testOwnMessageIsConfirmedByTheServersCopy() {
        let xml = CoTBuilder.messageEvent("Hi <all> & \u{1}you", to: .team(family), callsign: "Gaz")
        store.addOwn(xml, to: .team(family))
        XCTAssertEqual(store.messages.first?.isConfirmed, false)
        XCTAssertEqual(store.messages.first?.text, "Hi <all> & you")
        store.receive(xml)
        XCTAssertEqual(store.messages.map(\.isConfirmed), [true])
        XCTAssertEqual(store.messages.first.flatMap(store.destination), "Family")
        XCTAssertEqual(store.unreadCount, 0)
    }

    func testMessageToOnePersonNamesOnlyThem() {
        let xml = CoTBuilder.messageEvent("Hi", to: .person(uid: "MAYA", name: "Maya"), callsign: "Gaz")
        XCTAssertTrue(xml.contains("<dest uid=\"MAYA\"/>"))
        XCTAssertFalse(xml.contains("dest group"))
        store.receive(message("1", "Hi", extra: "<marti><dest callsign=\"Gaz\"/></marti>"))
        XCTAssertEqual(store.messages.first?.isDirect, true)
    }

    func testAnswersToAnInstructorsMessageGoToItsSender() {
        store.receive(message("1", "Help", extra: "<marti><dest group=\"skitak-instructors\"/></marti>"))
        XCTAssertEqual(store.messages.first?.isDirect, true)
        XCTAssertEqual(store.messages.first.flatMap(store.destination), "you")
        store.receive(catchUp("<team id=\"skitak-instructors\" name=\"Instructors\"/>"))
        XCTAssertEqual(store.messages.first.flatMap(store.destination), "Instructors")
    }

    func testCatchingUpDropsPointsRemovedMeanwhile() {
        store.receive(point("LUNCH", "Lunch"))
        store.receive(point("CAR", "Car"))
        let own = CoTBuilder.pointEvent(
            name: "Meet", at: CLLocationCoordinate2D(latitude: 45.4, longitude: 6.9), to: family, callsign: "Gaz"
        )
        store.addOwn(own, to: .team(family))  // not sent yet, so the server doesn't list it
        store.receive(catchUp("<team id=\"skitak-1\" name=\"Family\"/><item uid=\"CAR\"/>"))
        XCTAssertEqual(store.teams, [family])
        XCTAssertEqual(store.points.map(\.text), ["Car", "Meet"])
        store.receive(event("9", "t-x-d-d", "<link uid=\"CAR\"/><__forcedelete/>"))
        XCTAssertEqual(store.points.map(\.text), ["Meet"])
    }

    func testAsksOnceForThePicturesItNeeds() {
        var asked: [[String]] = []
        store.onMissingPictures = { asked.append($0.sorted()) }
        store.receive(catchUp("<choice path=\"1/Google/flag.png\" name=\"Meeting point\"/>"))
        let detail = "<usericon iconsetpath=\"2/Any/hut.png\"/><color argb=\"-65536\"/>"
        store.receive(event("HUT", "a-u-G", detail))
        store.receive(event("FOE", "a-h-G", ""))
        store.receive(event("FOE-2", "a-h-A", ""))
        store.receive(point("SPOT", "Spot"))
        XCTAssertEqual(asked, [["1/Google/flag.png"], ["2/Any/hut.png"], ["COT_MAPPING_2525B/a-h"]])
        XCTAssertEqual(store.item("HUT")?.argb, -65536)
        XCTAssertNil(store.item("SPOT")?.icon)

        store.receive(catchUp("<icon path=\"2/Any/hut.png\" png=\"aGk=\"/>"))
        XCTAssertEqual(store.picture("2/Any/hut.png"), Data("hi".utf8))
        XCTAssertEqual(store.points.count, 4)  // pictures alone don't replace the rest
        XCTAssertEqual(ShareStore(directory: directory).iconChoices.map(\.name), ["Meeting point"])
    }

    func testAsksForManyPicturesInTurns() {
        var asked: [Int] = []
        store.onMissingPictures = { asked.append($0.count) }
        store.receive(catchUp((1...60).map { "<choice path=\"1/G/\($0).png\" name=\"\($0)\"/>" }.joined()))
        store.receive(catchUp("<icon path=\"1/G/x.png\" png=\"aGk=\"/>"))
        XCTAssertEqual(asked, [50, 10])
    }

    func testReadsWhatAnOlderVersionSaved() throws {
        let saved = #"{"teams": [{"id": "skitak-1", "name": "Family"}], "items": []}"#
        try Data(saved.utf8).write(to: directory.appendingPathComponent("shared.json"))
        XCTAssertEqual(ShareStore(directory: directory).teams, [family])
    }

    func testAPointIsSentWithItsPicture() {
        let place = CLLocationCoordinate2D(latitude: 45.4, longitude: 6.9)
        store.addOwn(CoTBuilder.pointEvent(
            name: "Lunch", at: place, icon: "1/Google/dining.png", to: family, callsign: "Gaz"
        ), to: .team(family))
        XCTAssertEqual(store.points.first?.icon, "1/Google/dining.png")
        XCTAssertEqual(store.points.first?.text, "Lunch")
    }

    func testPeopleAreNotPoints() {
        store.receive(event("ANN", "a-f-G-U-C", "<contact callsign=\"Ann\" endpoint=\"*:-1:stcp\"/>"))
        store.receive(event("ANN", "a-f-G-U-C", "<contact callsign=\"Ann\"/><__group name=\"Cyan\"/>"))
        XCTAssertTrue(store.points.isEmpty)
    }

    func testSurvivesRestartUntilAnotherGroupIsJoined() {
        store.receive(message("1", "Hi"))
        store.receive(message("2", "Too old", age: 8 * 24 * 60 * 60))
        XCTAssertEqual(ShareStore(directory: directory).messages.map(\.text), ["Hi"])
        store.removeAll()
        XCTAssertTrue(ShareStore(directory: directory).messages.isEmpty)
    }
}

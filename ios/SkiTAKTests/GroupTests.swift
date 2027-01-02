import XCTest
@testable import SkiTAK

/// The XML is as OpenTAKServer 1.8.4 passed it on in a test with two phones.
final class GroupTests: XCTestCase {

    private func person(uid: String = "DEV-2", lat: String = "45.41", time: String = "09:52:56") -> String {
        """
        <event how="m-g" stale="2026-12-31T09:57:56.000Z" start="2026-12-31T\(time).000Z" \
        time="2026-12-31T\(time).000Z" type="a-f-G-U-C" uid="\(uid)" version="2.0">\
        <point ce="5.0" hae="2450.0" lat="\(lat)" le="8.0" lon="6.9"/><detail>\
        <takv device="iPhone" os="18" platform="iTAK" version="1"/>\
        <contact callsign="BoldLynx84" endpoint="*:-1:stcp"/>\
        <__group name="Orange" role="Team Member"/><track course="180" speed="7.5"/>\
        <status battery="80"/></detail></event>
        """
    }

    private func sos(cancelled: Bool = false) -> String {
        """
        <event how="m-g" stale="2026-12-31T09:58:01.000Z" start="2026-12-31T09:53:01.000Z" \
        time="2026-12-31T09:53:01.000Z" type="\(cancelled ? "b-a-o-can" : "b-a-o-tbl")" \
        uid="DEV-2-9-1-1" version="2.0"><point ce="5.0" hae="2450.0" lat="45.45" le="8.0" lon="6.9"/>\
        <detail><contact callsign="BoldLynx84"/>\
        <emergency \(cancelled ? "cancel=\"true\"" : "type=\"911\"")>BoldLynx84</emergency></detail></event>
        """
    }

    func testShowsAPersonAndWhenTheirPositionIsOld() throws {
        let group = GroupStore(ownUID: "ME")
        group.receive("<?xml version=\"1.0\"?>\n" + person())
        let shown = try XCTUnwrap(group.people["DEV-2"])
        XCTAssertEqual(shown.callsign, "BoldLynx84")
        XCTAssertEqual(shown.teamColor, "Orange")
        XCTAssertEqual(shown.latitude, 45.41)
        XCTAssertEqual(shown.speed, 7.5)
        XCTAssertEqual(shown.battery, 80)
        XCTAssertFalse(shown.isOutOfDate(at: shown.lastSeen.addingTimeInterval(299)))
        XCTAssertTrue(shown.isOutOfDate(at: shown.lastSeen.addingTimeInterval(301)))
    }

    func testLateArrivalsDoNotMoveSomeoneBack() {
        let group = GroupStore(ownUID: "ME")
        group.receive(person(lat: "45.42", time: "09:53:00"))
        group.receive(person(lat: "45.40", time: "09:52:00"))
        XCTAssertEqual(group.people["DEV-2"]?.latitude, 45.42)
    }

    func testIgnoresItselfMarkersAndUnknownPositions() {
        let group = GroupStore(ownUID: "ME")
        group.receive(person(uid: "ME"))
        group.receive(person().replacingOccurrences(of: "a-f-G-U-C", with: "b-m-p-s-m"))
        group.receive(person(lat: "0.0").replacingOccurrences(of: "lon=\"6.9\"", with: "lon=\"0.0\""))
        group.receive("not xml <event")
        XCTAssertTrue(group.people.isEmpty)
    }

    /// Anyone in the group can send these, and each would crash the app
    func testImpossibleNumbersAreIgnored() throws {
        let group = GroupStore(ownUID: "ME")
        for lat in ["90.0", "nan", "inf"] { group.receive(person(lat: lat)) }
        XCTAssertTrue(group.people.isEmpty)
        group.receive(person().replacingOccurrences(of: "speed=\"7.5\"", with: "speed=\"inf\""))
        XCTAssertNil(try XCTUnwrap(group.people["DEV-2"]).speed)
    }

    func testSOSIsReportedOnceAndCanBeCancelled() {
        let group = GroupStore(ownUID: "ME")
        var reported: [String] = []
        group.onSOS = { reported.append($0.callsign) }
        group.receive(sos())
        group.receive(sos())
        XCTAssertEqual(reported, ["BoldLynx84"])
        XCTAssertEqual(group.alerts["DEV-2"]?.latitude, 45.45)
        group.receive(sos(cancelled: true))
        XCTAssertTrue(group.alerts.isEmpty)
    }

    private func answer(_ detail: String) -> String {
        "<event uid=\"skitak-teams\" type=\"t-x-skitak\"><point lat=\"0\" lon=\"0\"/><detail>\(detail)</detail></event>"
    }

    func testAnSOSClearedWhileOutOfSignalGoesAway() {
        let group = GroupStore(ownUID: "ME")
        group.receive(sos())
        group.receive(answer("<__sos><sos uid=\"DEV-2\" clear=\"1\"/></__sos>"))
        XCTAssertEqual(group.clearable, ["DEV-2"])
        group.receive(answer("<__sos><sos uid=\"DEV-2\" clear=\"0\"/></__sos>"))
        XCTAssertEqual(group.clearable, [])
        group.receive(answer(""))  // a server that doesn't say
        XCTAssertNotNil(group.alerts["DEV-2"])
        group.receive(answer("<__sos/>"))
        XCTAssertTrue(group.alerts.isEmpty)
    }

    func testOnlyTheServerCanSayWhichSOSsAreOpen() {
        let list = "<__sos><sos uid=\"ME\" clear=\"1\"/></__sos>"
        XCTAssertEqual(CoTEvent.parse(answer(list))?.openSOS, ["ME": true])
        for inside in ["", "<event uid=\"skitak-teams\" type=\"t-x-skitak\"/>"] {
            let message = CoTEvent.parse("<event uid=\"A\" type=\"b-t-f\"><detail>\(inside)\(list)</detail></event>")
            XCTAssertEqual(message?.uid, "A")
            XCTAssertNil(message?.openSOS)
        }
    }

    func testHearsThatItsOwnSOSWasCleared() {
        let group = GroupStore(ownUID: "DEV-2")
        var cleared: [Date?] = []
        group.onOwnSOSCleared = { cleared.append($0) }
        group.receive(sos())
        group.receive(sos(cancelled: true))
        XCTAssertEqual(cleared, [CoTEvent.date("2026-12-31T09:53:01Z")])
    }

    func testReadsEveryDateFormTAKAppsUse() throws {
        let whole = try XCTUnwrap(CoTEvent.date("2026-12-31T09:52:56Z"))
        XCTAssertEqual(CoTEvent.date("2026-12-31T09:52:56.000Z"), whole)
        let micro = try XCTUnwrap(CoTEvent.date("2026-12-31T09:52:56.500000Z"))
        XCTAssertEqual(micro.timeIntervalSince(whole), 0.5, accuracy: 0.001)
    }
}

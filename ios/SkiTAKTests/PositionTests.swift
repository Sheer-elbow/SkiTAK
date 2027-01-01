import CoreLocation
import XCTest
@testable import SkiTAK

private func fix(
    metresNorth: Double = 0, after seconds: TimeInterval = 0,
    accuracy: Double = 5, speed: Double = -1, course: Double = -1
) -> CLLocation {
    CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 45.4483 + metresNorth / 111_132, longitude: 6.9806),
        altitude: 1850, horizontalAccuracy: accuracy, verticalAccuracy: 8,
        course: course, speed: speed,
        timestamp: Date(timeIntervalSince1970: 1_800_000_000 + seconds)
    )
}

final class SendPolicyTests: XCTestCase {

    func testMovingSendsEveryFiveMetres() {
        var policy = SendPolicy()
        XCTAssertTrue(policy.shouldSend(fix()))
        XCTAssertFalse(policy.shouldSend(fix(metresNorth: 3, after: 1)))
        XCTAssertTrue(policy.shouldSend(fix(metresNorth: 6, after: 2)))
    }

    func testStandingStillKeepsReporting() {
        var policy = SendPolicy()
        let sent = (0...120).filter { policy.shouldSend(fix(after: Double($0))) }
        XCTAssertEqual(sent, [0, 30, 60, 90, 120])
    }

    func testPoorFixesOnlyFillGaps() {
        var policy = SendPolicy()
        XCTAssertTrue(policy.shouldSend(fix()))
        XCTAssertFalse(policy.shouldSend(fix(metresNorth: 300, after: 30, accuracy: 400)))
        XCTAssertTrue(policy.shouldSend(fix(metresNorth: 300, after: 60, accuracy: 400)))
    }

    func testIgnoresInvalidAndRepeatedFixes() {
        var policy = SendPolicy()
        XCTAssertFalse(policy.shouldSend(fix(accuracy: -1)))
        XCTAssertTrue(policy.shouldSend(fix()))
        XCTAssertFalse(policy.shouldSend(fix(metresNorth: 50)))
    }
}

final class CoTBuilderTests: XCTestCase {

    private func parse(_ xml: String) throws -> [String: [String: String]] {
        final class Collector: NSObject, XMLParserDelegate {
            var elements: [String: [String: String]] = [:]
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                        qualifiedName: String?, attributes: [String: String]) {
                elements[name] = attributes
            }
        }
        let collector = Collector()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.delegate = collector
        XCTAssertTrue(parser.parse(), "Not valid XML: \(xml)")
        return collector.elements
    }

    func testPositionCarriesTheTimeOfTheFix() throws {
        let xml = try parse(CoTBuilder.positionEvent(
            location: fix(speed: 12.5, course: 270), callsign: "Gaz & <Co>",
            teamColor: "Cyan", batteryPercent: 80
        ))
        XCTAssertEqual(xml["event"]?["time"], "2027-01-15T08:00:00.000Z")
        XCTAssertEqual(xml["event"]?["stale"], "2027-01-15T08:05:00.000Z")
        XCTAssertEqual(xml["event"]?["uid"], CoTBuilder.deviceUID)
        XCTAssertEqual(xml["point"]?["lat"], "45.4483000")
        XCTAssertEqual(xml["point"]?["lon"], "6.9806000")
        XCTAssertEqual(xml["point"]?["hae"], "1850.0")
        XCTAssertEqual(xml["contact"]?["callsign"], "Gaz & <Co>")
        XCTAssertEqual(xml["__group"]?["name"], "Cyan")
        XCTAssertEqual(xml["track"], ["speed": "12.50", "course": "270.0"])
        XCTAssertEqual(xml["status"]?["battery"], "80")
        XCTAssertEqual(xml["takv"]?["platform"], "SkiTAK")
    }

    func testUnknownSpeedAndCourseAreLeftOut() throws {
        let xml = try parse(CoTBuilder.positionEvent(
            location: fix(), callsign: "Gaz", teamColor: "Cyan", batteryPercent: nil
        ))
        XCTAssertEqual(xml["track"], [:])
        XCTAssertNil(xml["status"])
    }

    func testSOSAndCancel() throws {
        let sos = try parse(CoTBuilder.emergencyEvent(location: fix(), callsign: "Gaz"))
        XCTAssertEqual(sos["event"]?["type"], "b-a-o-tbl")
        XCTAssertEqual(sos["emergency"], ["type": "911"])
        let cancel = try parse(CoTBuilder.emergencyCancelEvent(location: fix(), callsign: "Gaz"))
        XCTAssertEqual(cancel["emergency"], ["cancel": "true"])
        XCTAssertEqual(cancel["event"]?["uid"], sos["event"]?["uid"])
    }
}

final class GetHelpTests: XCTestCase {

    private func place(_ latitude: Double, _ longitude: Double, heightAccuracy: Double = 8) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            altitude: 939.6, horizontalAccuracy: 6, verticalAccuracy: heightAccuracy, timestamp: Date()
        )
    }

    func testPositionToReadOut() {
        XCTAssertEqual(place(45.4683, 6.9056).spokenPosition, "45.46830 north\n6.90560 east")
        XCTAssertEqual(place(-45.03, -3.5).spokenPosition, "45.03000 south\n3.50000 west")
    }

    func testHeightIsLeftOutWhenUnknown() {
        XCTAssertEqual(place(45, 6).heightText, "940 m")
        XCTAssertNil(place(45, 6, heightAccuracy: -1).heightText)
    }

    func testSharedTextHasThePositionAndALink() {
        let text = place(45.4683, 6.9056).shareText
        XCTAssertTrue(text.hasPrefix("I was at 45.46830,6.90560 at "))
        XCTAssertTrue(text.hasSuffix("query=45.46830,6.90560"))
    }
}

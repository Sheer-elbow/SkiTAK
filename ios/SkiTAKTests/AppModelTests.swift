import CoreLocation
import XCTest
@testable import SkiTAK

/// SOS across restarts and pauses. The server address refuses connections, so
/// everything stays queued, as it would without signal.
final class AppModelTests: XCTestCase {

    private var directory: URL!
    private var defaults: UserDefaults!
    private var cot: CoTClient!
    private var model: AppModel!

    private let fix = CLLocation(
        coordinate: CLLocationCoordinate2D(latitude: 45.4483, longitude: 6.9806),
        altitude: 1850, horizontalAccuracy: 5, verticalAccuracy: 8, timestamp: Date()
    )

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defaults = UserDefaults(suiteName: directory.lastPathComponent)
        ServerConfiguration(
            host: "127.0.0.1", port: 1, callsign: "KeenLynx3", teamColor: "Orange", teamName: "Alpha"
        ).save(to: defaults)
        startApp()
    }

    override func tearDown() {
        cot.disconnect()
        try? FileManager.default.removeItem(at: directory)
    }

    private func startApp() {
        cot?.disconnect()
        cot = CoTClient(defaults: defaults, events: EventQueue(directory: directory))
        model = AppModel(cot: cot, defaults: defaults)
    }

    private var queue: EventQueue { EventQueue(directory: directory) }

    /// Lets updates that were sent to the main thread arrive
    private func settle() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }

    private func sendSOSWithoutSignal() {
        cot.sendEmergency(location: fix)
        settle()
        startApp()
        XCTAssertEqual(model.sos, .waitingForSignal)
    }

    func testAnUnsentSOSCanBeCancelledAfterARestartWithoutAFix() {
        sendSOSWithoutSignal()
        XCTAssertNil(model.location.location)
        model.cancelSOS()
        settle()
        XCTAssertEqual(model.sos, .idle)
        XCTAssertFalse(queue.hasSOS)
        XCTAssertTrue(queue.next()?.xml.contains("cancel=\"true\"") ?? false)

        startApp()  // the cancel is still queued, but isn't an SOS
        XCTAssertEqual(model.sos, .idle)
    }

    func testAnSOSWaitingForAFixSurvivesARestart() {
        model.triggerSOS()
        XCTAssertEqual(model.sos, .waitingForFix)
        startApp()
        XCTAssertEqual(model.sos, .waitingForFix)
        model.location.onFix?(fix)
        XCTAssertEqual(model.sos, .waitingForSignal)
        XCTAssertTrue(queue.hasSOS)
    }

    func testJoiningAnotherServerDoesNotClaimAnUnsentSOSWasSent() {
        sendSOSWithoutSignal()
        var other = cot.configuration!
        other.callsign = "BoldFox7"
        cot.configure(other)
        settle()
        XCTAssertEqual(model.sos, .waitingForFix)
        model.location.onFix?(fix)
        XCTAssertTrue(queue.next()?.xml.contains("BoldFox7") ?? false)
    }

    func testAnSOSEndsWhenSomeoneElseClearsItButNotANewerOne() throws {
        let sent = Date(timeIntervalSinceNow: -60)
        defaults.set(try JSONEncoder().encode(AppModel.SOSState.sent(sent)), forKey: "skitak.sos")
        startApp()
        model.group.onOwnSOSCleared?(sent.addingTimeInterval(-10))
        XCTAssertEqual(model.sos, .sent(sent))
        model.group.onOwnSOSCleared?(sent.addingTimeInterval(10))
        XCTAssertEqual(model.sos, .idle)
    }

    /// The server had it, but its answer was lost, and someone cleared it meanwhile
    func testAnUnconfirmedSOSIsNotSentAgainOnceItWasCleared() {
        sendSOSWithoutSignal()
        model.group.onOwnSOSCleared?(Date(timeIntervalSinceNow: -60))  // an earlier one
        XCTAssertEqual(model.sos, .waitingForSignal)
        XCTAssertTrue(queue.hasSOS)
        model.group.onOwnSOSCleared?(Date(timeIntervalSinceNow: 60))
        settle()
        XCTAssertEqual(model.sos, .idle)
        XCTAssertFalse(queue.hasSOS)
    }
}

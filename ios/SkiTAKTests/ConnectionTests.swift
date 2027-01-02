import Combine
import CoreLocation
import XCTest
@testable import SkiTAK

/// Joins and talks to `ios/test-server.py`, using the real Keychain and TLS.
/// Skipped unless SKITAK_TEST_PAYLOAD names the payload.json it wrote.
final class ConnectionTests: XCTestCase {

    private var directory: URL!
    private var defaults: UserDefaults!
    private var client: CoTClient!
    private var acknowledged: [String] = []
    private var subscriptions = Set<AnyCancellable>()

    override func setUpWithError() throws {
        guard let path = ProcessInfo.processInfo.environment["SKITAK_TEST_PAYLOAD"] else {
            throw XCTSkip("Needs ios/test-server.py")
        }
        let payload = try JSONDecoder().decode(
            EnrollmentPayload.self, from: Data(contentsOf: URL(fileURLWithPath: path))
        )
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defaults = UserDefaults(suiteName: directory.lastPathComponent)
        client = makeClient()
        try DeepLinkHandler.install(payload, invitedBy: "unused.example", cotClient: client)
    }

    override func tearDown() {
        client?.disconnect()
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    private func makeClient() -> CoTClient {
        let client = CoTClient(defaults: defaults, events: EventQueue(directory: directory))
        client.incomingCoT
            .filter { !$0.contains(CoTBuilder.syncType) }  // sent on every connection
            .sink { [weak self] xml in self?.acknowledged.append(xml) }
            .store(in: &subscriptions)
        return client
    }

    private func usePort(_ port: UInt16) {
        var configuration = client.configuration!
        configuration.port = port
        client.configure(configuration)
    }

    /// Generous, because a simulator that has just started can take 15 s or
    /// more over its first connection
    private func wait(_ timeout: TimeInterval = 60, for condition: @escaping () -> Bool) {
        let done = expectation(for: NSPredicate { _, _ in condition() }, evaluatedWith: nil)
        wait(for: [done], timeout: timeout)
    }

    private var acknowledgedTypes: [String] {
        acknowledged.compactMap { xml in
            xml.range(of: "type=\"[^\"]+\"", options: .regularExpression)
                .map { String(xml[$0].dropFirst(6).dropLast()) }
        }
    }

    private func fix(_ n: Double = 0) -> CLLocation {
        CLLocation(
            coordinate: CLLocationCoordinate2D(latitude: 45.4483 + n / 1000, longitude: 6.9806),
            altitude: 1850, horizontalAccuracy: 5, verticalAccuracy: 8, timestamp: Date()
        )
    }

    func testJoinsAndSendsPositionWithItsOwnCertificate() {
        client.connect()
        wait { self.client.connectionState == .connected }
        client.sendPosition(fix())
        wait { self.acknowledged.count == 1 }
        XCTAssertEqual(acknowledgedTypes, ["a-f-G-U-C"])
        XCTAssertTrue(acknowledged.first?.contains("cn=\"KeenLynx3\"") ?? false)
        wait { self.client.queuedEventCount == 0 }
    }

    func testReconnectsAfterTheAppRestarts() {
        client.disconnect()
        client = makeClient()
        XCTAssertEqual(client.configuration?.callsign, "KeenLynx3")
        XCTAssertEqual(client.configuration?.teamColor, "Orange")
        client.connect()
        wait { self.client.connectionState == .connected }
    }

    func testOfflineEventsArriveInOrderBehindTheSOS() {
        client.sendPosition(fix(1))
        client.sendPosition(fix(2))
        client.sendEmergency(location: fix(3))
        wait { self.acknowledged.count == 4 }
        // The server must learn who this is before it sees the SOS
        XCTAssertEqual(acknowledgedTypes, ["a-f-G-U-C", "b-a-o-tbl", "a-f-G-U-C", "a-f-G-U-C"])
        wait { !self.client.isSOSQueued && self.client.queuedEventCount == 0 }
    }

    func testNothingIsLostWhenTheConnectionDrops() {
        usePort(18090)
        client.sendPosition(fix())
        client.sendEmergency(location: fix())
        wait { self.acknowledged.count == 3 }
        XCTAssertEqual(acknowledgedTypes, ["a-f-G-U-C", "b-a-o-tbl", "a-f-G-U-C"])
    }

    /// The server's connection to its message broker once stalled like this
    func testAnSOSIsSentAgainUntilTheServerConfirmsIt() {
        usePort(18094)
        client.sendEmergency(location: fix())
        wait { self.acknowledgedTypes.contains("a-f-G-U-C") }
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        XCTAssertFalse(acknowledgedTypes.contains("b-a-o-tbl"))
        XCTAssertTrue(client.isSOSQueued)  // so the app doesn't say that it was sent

        client.sendPosition(fix())  // positions don't wait for the answer
        wait(10) { self.acknowledgedTypes == ["a-f-G-U-C", "a-f-G-U-C"] }
        XCTAssertTrue(client.isSOSQueued)

        wait { !self.client.isSOSQueued }
        XCTAssertEqual(acknowledgedTypes.filter { $0 == "b-a-o-tbl" }.count, 1)
    }

    func testPausingAfterAnSOSStaysPausedUntilItIsCancelled() {
        let model = AppModel(cot: client, defaults: defaults)
        client.sendEmergency(location: fix())
        wait { self.acknowledgedTypes.last == "b-a-o-tbl" && !self.client.isUrgentQueued }

        model.setSharing(false)
        wait { self.client.connectionState == .disconnected }
        model.resume()  // as when the app comes back to the front
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        XCTAssertEqual(client.connectionState, .disconnected)

        client.cancelEmergency(location: nil)
        wait { self.acknowledgedTypes.last == "b-a-o-can" }
        wait { self.client.connectionState == .disconnected }
    }

    func testShowsTheRestOfTheGroup() throws {
        usePort(18092)
        let group = GroupStore()
        let shared = ShareStore(directory: directory)
        let routes = RouteStore(directory: directory)
        let model = AppModel(cot: client, group: group, shared: shared, routes: routes, defaults: defaults)
        client.sendPosition(fix())
        client.connect()
        wait { group.people.count == 2 }
        XCTAssertEqual(group.people["TEST-1"]?.callsign, "SwiftHare22")
        XCTAssertEqual(group.people["TEST-2"]?.teamColor, "Cyan")
        XCTAssertEqual(model.sos, .idle)

        // The server sends what this phone missed as soon as it connects
        wait { shared.teams.count == 2 && shared.messages.count == 1 && shared.points.count == 1 }
        wait { shared.picture(shared.iconChoices.first?.path) != nil }
        model.sendMessage("On my way", to: .team(shared.teams[0]))
        XCTAssertEqual(shared.messages.last?.isConfirmed, false)
        wait { shared.messages.last?.isConfirmed == true }
        XCTAssertEqual(shared.messages.count, 2)

        wait { routes.shown.map(\.name) == ["Morning loop"] && routes.teams.count == 1 }
        var route = RouteDraft.new(name: "Mine", points: routes.shown[0].points).route
        route.teams = ["skitak-1"]
        model.saveRoute(route)
        XCTAssertEqual(routes.route(route.id)?.isConfirmed, false)
        wait { routes.route(route.id)?.isConfirmed == true }
        model.deleteRoute(route.id)
        wait { self.client.queuedEventCount == 0 }
        XCTAssertEqual(routes.routes.map(\.name), ["Morning loop"])
    }

    func testRefusesAServerWithAStrangersCertificate() { assertRefuses(port: 18091) }

    /// Everyone in the group has a certificate from the same CA as the server
    func testRefusesAnotherMemberPosingAsTheServer() { assertRefuses(port: 18093) }

    private func assertRefuses(port: UInt16) {
        usePort(port)
        var wasConnected = false
        client.$connectionState.sink { if $0 == .connected { wasConnected = true } }
            .store(in: &subscriptions)
        client.sendPosition(fix())
        client.connect()
        wait { if case .failed = self.client.connectionState { return true } else { return false } }
        XCTAssertFalse(wasConnected)
        XCTAssertEqual(client.queuedEventCount, 1)
        XCTAssertTrue(acknowledged.isEmpty)
    }

    func testCertificatesAreInTheKeychain() throws {
        XCTAssertNil(CertificateManager.certificate(from: Data("nonsense".utf8)))
        XCTAssertNotNil(CertificateManager.shared.loadCACert())
        XCTAssertNotNil(CertificateManager.shared.loadIdentity())
    }
}

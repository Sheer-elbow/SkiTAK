import XCTest
@testable import SkiTAK

final class RouteLineTests: XCTestCase {

    private func read(_ gpx: String, fileName: String = "file") throws -> (name: String, points: [RoutePoint]) {
        try RouteLine.read(Data(gpx.utf8), fileName: fileName)
    }

    private func point(_ latitude: Double, _ longitude: Double, _ height: Int? = nil) -> RoutePoint {
        RoutePoint(latitude: latitude, longitude: longitude, height: height.map(Double.init))!
    }

    func testReadsATrackAndNothingElse() throws {
        let (name, points) = try read("""
        <?xml version="1.0"?>
        <gpx version="1.1" xmlns="http://www.topografix.com/GPX/1/1">
        <metadata><author><name>Someone Private</name></author></metadata>
        <wpt lat="1" lon="2"><name>Hut</name></wpt>
        <trk><name>Ivy &amp; co</name><trkseg>
        <trkpt lat="45.44" lon="6.923"><ele>2576.4</ele><time>2026-12-30T10:00:00Z</time></trkpt>
        <trkpt lat="91" lon="6.9"/><trkpt lat="nan" lon="6.9"/>
        <trkpt lat="45.447" lon="6.915"><ele>1e99</ele></trkpt>
        </trkseg></trk></gpx>
        """)
        XCTAssertEqual(name, "Ivy & co")
        XCTAssertEqual(points, [point(45.44, 6.923, 2576), point(45.447, 6.915)])
    }

    func testReadsOtherFormsOfGPX() throws {
        let route = try read("<gpx><rte><rtept lat='45' lon='6'/><rtept lat='45.1' lon='6'/></rte></gpx>", fileName: "Loop")
        XCTAssertEqual(route.name, "Loop")
        XCTAssertEqual(route.points.count, 2)
        let prefixed = try read(
            "<g:gpx xmlns:g='http://www.topografix.com/GPX/1/0'><g:trk><g:name>A</g:name><g:trkseg>"
                + "<g:trkpt lat='45' lon='6'/><g:trkpt lat='45.1' lon='6'/></g:trkseg></g:trk></g:gpx>"
        )
        XCTAssertEqual(prefixed.name, "A")
        XCTAssertEqual(prefixed.points.count, 2)
    }

    func testRefusesWhatIsNotARoute() {
        func assertRefused(_ text: String, _ expected: RouteLine.FileError, line: UInt = #line) {
            XCTAssertThrowsError(try read(text), line: line) {
                XCTAssertEqual($0 as? RouteLine.FileError, expected, line: line)
            }
        }
        assertRefused("", .notGPX)
        assertRefused("<html>nope</html>", .notGPX)
        assertRefused("<gpx><trk>", .notGPX)
        assertRefused("<gpx><trk><trkseg><trkpt lat='45' lon='6'/></trkseg></trk></gpx>", .empty)
        assertRefused(String(repeating: " ", count: RouteLine.maxFile + 1), .tooBig)
    }

    /// A kilobyte that would grow to fill the memory, and one that would read another file
    func testRefusesBoobyTrappedFiles() throws {
        let line = "<trkpt lat='45' lon='6'/><trkpt lat='45.1' lon='6'/></trkseg></trk></gpx>"
        var bomb = "<!DOCTYPE gpx [<!ENTITY a0 \"lol\">"
        for level in 1...30 {
            bomb += "<!ENTITY a\(level) \"" + String(repeating: "&a\(level - 1);", count: 10) + "\">"
        }
        XCTAssertThrowsError(try read(bomb + "]><gpx><trk><name>&a30;</name><trkseg>" + line))

        let secret = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("secret".utf8).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }
        let thief = "<!DOCTYPE gpx [<!ENTITY x SYSTEM \"\(secret.absoluteString)\">]><gpx><trk><name>A&x;</name><trkseg>"
        XCTAssertFalse(((try? read(thief + line))?.name ?? "").contains("secret"))
    }

    func testThinsALongTrackButKeepsItsShapeAndEnds() throws {
        let long = (0..<50_000).map { point(45.45 + sin(Double($0) / 300) / 50, 6.9 + Double($0) / 200_000) }
        let started = Date()
        let thinned = RouteLine.thinned(long)
        XCTAssertLessThan(Date().timeIntervalSince(started), 20)
        XCTAssertLessThanOrEqual(thinned.count, RouteLine.maxPoints)
        XCTAssertGreaterThan(thinned.count, 100)
        XCTAssertEqual(thinned.first, long.first)
        XCTAssertEqual(thinned.last, long.last)

        let straight = (0...1000).map { point(45 + Double($0) / 10_000, 6) }
        XCTAssertEqual(RouteLine.thinned(straight), [straight[0], straight[1000]])
        XCTAssertEqual(RouteLine.thinned(Array(straight.prefix(300))).count, 300)
    }

    func testMeasures() {
        // The website gives the same for the same line
        let line = [point(45.44, 6.923, 2576), point(45.447, 6.915, 2400), point(45.448, 6.91, 2405), point(45.452, 6.901, 2110)]
        let text = RouteLine.describe(line)
        XCTAssertTrue(text.hasSuffix(" km · 466 m down"), text)
        XCTAssertEqual(RouteLine.describe([point(45, 6), point(45.005, 6, 2000)]), "556 m")
    }

    func testExportedFileReadsBack() throws {
        let points = [point(45.44, 6.923, 2576), point(-45.447, 6.915)]
        let (name, read) = try read(RouteLine.gpx(name: "A <b> & \"c\"", points: points))
        XCTAssertEqual(name, "A <b> & \"c\"")
        XCTAssertEqual(read, points)
    }

    func testTheServersLineMustBeWhole() {
        let points = [point(45.44, 6.923, 2576), point(-45.447, 6.915)]
        XCTAssertEqual(RouteLine.text(points), "45.44000,6.92300,2576 -45.44700,6.91500")
        XCTAssertEqual(RouteLine.points(in: RouteLine.text(points)), points)
        for wrong in ["", "45,6", "45,6 46", "45,6 x,6", "45,6 99,6", "45,6 nan,6", "45,6 1,2,3,4"] {
            XCTAssertNil(RouteLine.points(in: wrong), wrong)
        }
    }

    func testDrawing() {
        var draft = RouteDraft.new()
        [point(1, 1), point(2, 2), point(3, 3)].forEach { draft.tap(at: $0) }
        draft.tap(point: 1)
        draft.tap(at: point(5, 5))  // moves it
        XCTAssertEqual(draft.route.points, [point(1, 1), point(5, 5), point(3, 3)])
        XCTAssertNil(draft.picked)
        draft.tap(point: 0)
        draft.removePoint()
        draft.removePoint()
        XCTAssertEqual(draft.route.points, [point(5, 5)])
        draft.tap(point: 9)
        XCTAssertNil(draft.picked)
    }

    func testTheMapGetsNoNames() {
        let id = "0a000000-0000-4000-8000-000000000001"
        let line = MapLine(id: id, points: [point(45, 6), point(46, 7)], isSelected: false)
        let json = String(decoding: MapLine.json([line]), as: UTF8.self)
        XCTAssertTrue(json.contains("[6,45]"), json)
        XCTAssertTrue(json.contains("#7c3aed"), json)  // the same colour as on the website
    }
}

final class RouteStoreTests: XCTestCase {

    private let first = "0a000000-0000-4000-8000-000000000001"
    private let second = "0b000000-0000-4000-8000-000000000002"
    private var directory: URL!
    private var store: RouteStore!
    private var asked: [String] = []
    private var news: [String] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        asked = []
        news = []
        store = RouteStore(directory: directory)
        store.onAsk = { self.asked.append($0) }
        store.onNew = { self.news.append($0.name) }
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func event(_ detail: String, type: String = CoTBuilder.routesType) -> String {
        "<event uid=\"1\" type=\"\(type)\"><point lat=\"0\" lon=\"0\"/><detail>\(detail)</detail></event>"
    }

    /// As server/skitak/routes.py writes one
    private func route(
        _ id: String, v: Int = 1, name: String = "Loop", to: String = "Family", own: Int = 0, isPublic: Int = 0
    ) -> String {
        event("<route id=\"\(id)\" v=\"\(v)\" name=\"\(name)\" by=\"Anna\" to=\"\(to)\" own=\"\(own)\" public=\"\(isPublic)\""
            + " line=\"45.4,6.9,2100 45.5,6.9\">" + (own == 1 ? "<team id=\"skitak-1\"/><person id=\"7\"/>" : "") + "</route>")
    }

    private func list(_ ids: String...) -> String {
        event("<routes><team id=\"skitak-1\" name=\"Family\" color=\"Green\"/><person id=\"7\" name=\"Ivy\"/>"
            + ids.map { "<has id=\"\($0)\" v=\"1\"/>" }.joined() + "</routes>")
    }

    private func own(_ name: String = "Mine") -> Route {
        Route(id: second, name: name, points: [RoutePoint(latitude: 45, longitude: 6)!, RoutePoint(latitude: 46, longitude: 6)!],
              teams: ["skitak-1"], people: ["7"])
    }

    func testAsksOnConnectingAndWhenOneChanged() {
        store.receive(route(first, v: 42))
        store.receive(event("<team id=\"skitak-1\" name=\"Family\"/>", type: CoTBuilder.syncType))
        XCTAssertEqual(asked.count, 1)
        XCTAssertTrue(asked[0].contains("<ask/><has id=\"\(first)\" v=\"42\"/>"))
        store.receive(event("<icon path=\"a\" png=\"\"/>", type: CoTBuilder.syncType))  // only pictures
        store.receive(event("<changed/>", type: "b-t-f"))
        XCTAssertEqual(asked.count, 1)
        store.receive(event("<changed/>"))
        XCTAssertEqual(asked.count, 2)
    }

    func testShowsAndAnnouncesWhatIsSharedButNotWhatIsPublic() {
        store.receive(route(first, name: "Old"))
        store.receive(list(first))
        XCTAssertEqual(news, [])  // there before this phone joined
        XCTAssertEqual(store.teams, [RouteStore.Choice(id: "skitak-1", name: "Family", colour: "Green")])
        XCTAssertEqual(store.people.map(\.name), ["Ivy"])
        store.receive(route(second, name: "Open", to: "", isPublic: 1))
        XCTAssertEqual(store.shown.map(\.name), ["Old"])
        XCTAssertEqual(store.route(second)?.audience, "From Anna to everyone on SkiTAK")
        store.receive(list(first))
        store.receive(route(second, name: "New", to: "you"))
        XCTAssertEqual(news, ["New"])
        store.show(second, false)
        store.receive(route(second, v: 2, name: "Newer", to: "you"))
        XCTAssertEqual(news, ["New"])
        XCTAssertEqual(store.route(second)?.isShown, false)
        XCTAssertEqual(store.routes.map(\.name), ["Newer", "Old"])
    }

    func testForgetsWhatItMayNoLongerSee() {
        store.receive(route(first))
        store.receive(list(first))
        store.receive(list())
        XCTAssertTrue(store.routes.isEmpty)
        XCTAssertTrue(RouteStore(directory: directory).routes.isEmpty)
    }

    func testOwnRouteWaitsForTheServer() throws {
        store.receive(list())
        let xml = store.saveOwn(own("A & B"))
        XCTAssertTrue(xml.contains("name=\"A &amp; B\" public=\"0\" line=\"45.00000,6.00000 46.00000,6.00000\">"
            + "<team id=\"skitak-1\"/><person id=\"7\"/></save>"), xml)
        store.receive(list())  // an answer from before it arrived
        XCTAssertEqual(store.route(second)?.isConfirmed, false)
        XCTAssertEqual(store.route(second)?.audience, "Shared with Family, Ivy")
        store.ask()
        XCTAssertFalse(asked[0].contains(second))

        store.receive(route(second, name: "A &amp; B", to: "Family, Ivy", own: 1))
        store.receive(list(second))
        XCTAssertEqual(store.route(second)?.isConfirmed, true)
        XCTAssertEqual(store.route(second)?.teams, ["skitak-1"])
        XCTAssertEqual(store.route(second)?.people, ["7"])
        XCTAssertEqual(store.shown.count, 1)
        XCTAssertEqual(news, [])
    }

    func testIgnoresBrokenRoutes() {
        store.receive(route("not-an-id"))
        store.receive(event("<route id=\"\(first)\" name=\"A\" line=\"45,6\"><team id=\"x\"/></route>"))
        store.receive(event("<route"))
        XCTAssertTrue(store.routes.isEmpty)
    }

    func testSurvivesRestartUntilAnotherGroupIsJoined() {
        store.receive(route(first))
        XCTAssertEqual(RouteStore(directory: directory).routes.map(\.name), ["Loop"])
        store.draft = .new()
        store.removeAll()
        XCTAssertNil(store.draft)
        XCTAssertTrue(RouteStore(directory: directory).routes.isEmpty)
    }

    /// 400 points must fit in one 16 kB TLS record (server/skitak/routes.py)
    func testTheLongestEventsFit() {
        var longest = own(String(repeating: "&", count: 64))
        longest.points = Array(repeating: RoutePoint(latitude: -45.12345, longitude: -106.12345, height: 2000)!, count: 400)
        XCTAssertLessThan(CoTBuilder.saveRouteEvent(longest).utf8.count, 16_000)
        longest.version = "1798765432100"
        XCTAssertLessThan(CoTBuilder.askForRoutesEvent(having: Array(repeating: longest, count: 200)).utf8.count, 16_000)
    }

    func testOpensAFileHandedOverByAnotherApp() async throws {
        let inbox = directory.appendingPathComponent("Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let file = inbox.appendingPathComponent("Morning.gpx")
        // Above Tignes, where the app has heights
        try Data("<gpx><trk><trkpt lat='45.44' lon='6.923'/><trkpt lat='45.452' lon='6.901'/></trk></gpx>".utf8).write(to: file)
        store.open(file, fromAnotherApp: true)
        XCTAssertTrue(store.hasOpenedFile)
        for _ in 0..<100 where store.draft == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(store.draft?.route.name, "Morning")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        let heights = store.draft?.route.points.map(\.height)
        XCTAssertEqual(heights, [2517, 2137])
    }
}

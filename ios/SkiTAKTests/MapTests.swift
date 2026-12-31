import CoreLocation
import XCTest
@testable import SkiTAK

final class MapTests: XCTestCase {

    func testStyleShowsOnlyTheChosenLayers() throws {
        let json = MapLayers.styleJSON(base: "ign", overlays: ["slopes", "slopes-italy"])
        let style = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let layers = try XCTUnwrap(style["layers"] as? [[String: Any]])
        let visible = layers.filter { ($0["layout"] as? [String: String])?["visibility"] == "visible" }
        XCTAssertEqual(visible.compactMap { $0["id"] as? String }, ["ign", "slopes", "slopes-italy"])
        XCTAssertEqual(layers.count, (style["sources"] as? [String: Any])?.count)
    }

    func testItalianSlopesAreInTheApp() throws {
        XCTAssertNotNil(Bundle.main.url(forResource: "via-lattea-slopes", withExtension: "mbtiles"))
        XCTAssertTrue(MapLayers.styleJSON(base: "topo", overlays: []).contains("mbtiles:"))
    }

    /// A real reply, for a point near Sestriere
    private func piedmontReply() throws -> Data {
        try XCTUnwrap(Data(base64Encoded: """
        SUkqAAgAAAAUAAABAwABAAAAAwAAAAEBAwABAAAAAwAAAAIBAwABAAAAIAAAAAMBAwABAAAAAQAAAAYBAwABAAAAAQAAABEBBAAB\
        AAAArgEAABUBAwABAAAAAQAAABYBAwABAAAAAwAAABcBBAABAAAAJAAAABoBBQABAAAA/gAAABsBBQABAAAABgEAABwBAwABAAAA\
        AQAAACgBAwABAAAAAgAAAFMBAwABAAAAAwAAAA6DDAADAAAADgEAAIKEDAAGAAAAJgEAAK+HAwAgAAAAVgEAALCHDAACAAAAlgEA\
        ALGHAgAIAAAApgEAAIGkAgAEAAAALTk5AAAAAABIAAAAAQAAAEgAAAABAAAAAIA16dDLJD8AAEj/U3wdPwAAAAAAAAAAAAAAAAAA\
        AAAAAAAAAAAAAAAAAAAAAAAA0IGXc2VwG0B4Wekgn3lGQAAAAAAAAAAAAQABAAAABwAABAAAAQACAAEEAAABAAEAAAgAAAEA5hAB\
        CLGHBwAAAAYIAAABAI4jCQiwhwEAAQALCLCHAQAAAIhtdJYdpHJAAAAAQKZUWEFXR1MgODR8AKg67kTfse5EieHuRLn47UR7U+5E\
        Z3XuRKu37URX5u1EyeztRA==
        """))
    }

    func testReadsPiedmontsReply() throws {
        let reply = try piedmontReply()
        let terrain = try PiedmontHeights.parse(reply)
        XCTAssertEqual(terrain.height, 1906.6, accuracy: 0.1)
        XCTAssertEqual(terrain.slope, 16.5, accuracy: 0.5)
        XCTAssertEqual(terrain.facing, "south-west")

        XCTAssertThrowsError(try PiedmontHeights.parse(Data("<?xml version='1.0'?>".utf8)))
        XCTAssertThrowsError(try PiedmontHeights.parse(reply.prefix(440)))
        var outside = reply
        outside.replaceSubrange(outside.count - 4..<outside.count, with: [0, 0, 0xC6, 0xC2])  // -99
        XCTAssertThrowsError(try PiedmontHeights.parse(outside)) {
            XCTAssertEqual($0 as? TerrainError, .notCovered)
        }
    }

    /// Tignes is inside the rough box around Piedmont, so both are asked there
    func testUsesPiedmontInItalyAndIGNWhereItHasNothing() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeightServers.self]
        let session = URLSession(configuration: configuration)
        defer { HeightServers.replies = [:] }
        let french = Data(#"{"elevations": [2100, 2100, 2100, 2100, 2100]}"#.utf8)
        let sestriere = CLLocationCoordinate2D(latitude: 44.957, longitude: 6.879)
        let tignes = CLLocationCoordinate2D(latitude: 45.468, longitude: 6.906)
        let piedmont = try piedmontReply()

        HeightServers.replies = [HeightServers.italy: piedmont, HeightServers.france: french]
        let inItaly = try await TerrainService.lookUp(sestriere, session: session)
        XCTAssertEqual(inItaly.height, 1906.6, accuracy: 0.1)

        // Piedmont says it has no data (-99)
        var outside = piedmont
        outside.replaceSubrange(outside.count - 4..<outside.count, with: [0, 0, 0xC6, 0xC2])
        HeightServers.replies[HeightServers.italy] = outside
        let inTignes = try await TerrainService.lookUp(tignes, session: session)
        XCTAssertEqual(inTignes.height, 2100)

        // Piedmont's server is down
        HeightServers.replies = [HeightServers.france: french]
        let withoutItaly = try await TerrainService.lookUp(tignes, session: session)
        XCTAssertEqual(withoutItaly.height, 2100)
    }

    func testSlopeAndTheWayItFaces() {
        // Drops 25 m over 25 m towards the east: 45°, facing east
        let east = Terrain(centre: 2000, north: 2000, south: 2000, east: 1987.5, west: 2012.5, spacing: 12.5)
        XCTAssertEqual(east.slope, 45, accuracy: 0.01)
        XCTAssertEqual(east.facing, "east")
        XCTAssertEqual(east.band?.name, "over 45°")

        let north = Terrain(centre: 2000, north: 1992, south: 2008, east: 2000, west: 2000, spacing: 12.5)
        XCTAssertEqual(north.slope, 32.62, accuracy: 0.01)
        XCTAssertEqual(north.facing, "north")
        XCTAssertEqual(north.band?.name, "30–35°")

        let flat = Terrain(centre: 2000, north: 2000, south: 2000, east: 2000, west: 2000, spacing: 12.5)
        XCTAssertTrue(flat.isNearlyFlat)
        XCTAssertNil(flat.band)
        XCTAssertEqual(Terrain.compassPoint(350), "north")
    }

    func testReadsIGNsReply() throws {
        let terrain = try TerrainService.parse(Data(#"{"elevations": [2135.27, 2140, 2130, 2135, 2135]}"#.utf8))
        XCTAssertEqual(terrain.height, 2135.27)
        XCTAssertEqual(terrain.facing, "south")
        XCTAssertThrowsError(
            try TerrainService.parse(Data(#"{"elevations": [-99999, -99999, -99999, -99999, -99999]}"#.utf8))
        ) { XCTAssertEqual($0 as? TerrainError, .notCovered) }
        XCTAssertThrowsError(try TerrainService.parse(Data("busy".utf8)))
    }

    func testAsksIGNForFivePointsInOneRequest() throws {
        let url = TerrainService.url(for: CLLocationCoordinate2D(latitude: 45.452, longitude: 6.901))
        let items = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(items.first { $0.name == "lat" }?.value,
                       "45.452000|45.452112|45.451888|45.452000|45.452000")
        XCTAssertEqual(items.first { $0.name == "lon" }?.value?.split(separator: "|").count, 5)
    }
}

/// Stands in for both height servers. A host without a reply can't be reached.
private final class HeightServers: URLProtocol {
    static let france = "data.geopf.fr"
    static let italy = "geomap.reteunitaria.piemonte.it"
    static var replies: [String: Data] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let data = Self.replies[url.host ?? ""],
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

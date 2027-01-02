import CoreLocation
import UIKit
import XCTest
@testable import SkiTAK

final class MapTests: XCTestCase {

    func testStyleShowsOnlyTheChosenLayers() throws {
        let json = MapLayers.styleJSON(base: "ign", overlays: ["slopes", "slopes-italy"])
        let style = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let layers = try XCTUnwrap(style["layers"] as? [[String: Any]])
        let visible = layers.filter { ($0["layout"] as? [String: String])?["visibility"] == "visible" }
        XCTAssertEqual(visible.compactMap { $0["id"] as? String }, ["in-app", "ign", "slopes", "slopes-italy"])
        // One source for each, apart from the routes' three layers
        XCTAssertEqual(layers.count, try XCTUnwrap(style["sources"] as? [String: Any]).count + 2)
    }

    func testOpensOnOpenStreetMapInTheUKOnly() {
        func base(_ latitude: Double, _ longitude: Double) -> String {
            MapLayers.defaultBase(at: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)).id
        }
        XCTAssertEqual(base(51.5, -0.1), "osm")     // London
        XCTAssertEqual(base(57.1, -3.7), "osm")     // the Cairngorms
        XCTAssertEqual(base(54.6, -5.9), "osm")     // Belfast
        XCTAssertEqual(base(45.455, 6.925), "topo") // Tignes
        XCTAssertEqual(base(44.96, 6.88), "topo")   // Sestriere
        XCTAssertEqual(base(48.86, 2.35), "topo")   // Paris
    }

    func testThePisteMapAndItalianSlopesAreInTheApp() throws {
        for file in ["piste-map", "via-lattea-slopes"] {
            XCTAssertNotNil(Bundle.main.url(forResource: file, withExtension: "mbtiles"), file)
        }
        XCTAssertTrue(MapLayers.styleJSON(base: "topo", overlays: []).contains("mbtiles:"))
    }

    func testKnowsWhenSlopeColoursCannotLoad() async {
        defer { FakeServers.replies = [:] }
        FakeServers.replies = [FakeServers.ign: Data()]
        let withSignal = await MapLayers.slopesCanLoad(session: FakeServers.session())
        XCTAssertTrue(withSignal)
        FakeServers.replies = [:]
        let without = await MapLayers.slopesCanLoad(session: FakeServers.session())
        XCTAssertFalse(without)
    }

    /// The 3D page is allowed to reach the map services, and nothing else
    func test3DPageReachesOnlyTheMapServices() throws {
        let page = String(decoding: try XCTUnwrap(Map3DFiles.file(at: "/index.html")).data, as: UTF8.self)
        let rule = try XCTUnwrap(page.firstMatch(of: #/connect-src 'self' ([^"]*)"/#)).1
        let services = Set((MapLayers.bases + MapLayers.overlays).flatMap(\.tiles).compactMap { address in
            address.split(separator: "/").dropFirst().first.map { "https://\($0)" }
        })
        XCTAssertEqual(Set(rule.split(separator: " ").map(String.init)), services)
    }

    func test3DPageGetsOnlyItsOwnFiles() throws {
        for path in ["/map3d.js", "/maplibre-gl.js", "/maplibre-gl.css"] {
            XCTAssertNotNil(Map3DFiles.file(at: path), path)
        }
        // Above Tignes, and a slope tile near Sestriere, which are both in the app
        XCTAssertEqual(Map3DFiles.file(at: "/heights/13/4253/2932.webp")?.type, "image/webp")
        // Ben Nevis
        XCTAssertEqual(Map3DFiles.file(at: "/heights/11/995/629.webp")?.type, "image/webp")
        XCTAssertEqual(Map3DFiles.file(at: "/bundled/via-lattea-slopes/13/4252/2947")?.type, "image/png")
        // The map in the app, at Tignes and at Sestriere
        for path in ["/bundled/piste-map/14/8506/5863", "/bundled/piste-map/14/8505/5896"] {
            let tile = try XCTUnwrap(Map3DFiles.file(at: path), path)
            XCTAssertEqual(tile.type, "image/webp")
            XCTAssertEqual(UIImage(data: tile.data)?.size.width, 512)
        }
        for path in ["/", "/../Info.plist", "/heights/../map3d/map3d.js", "/Info.plist", "/heights/13/0/0.webp",
                     "/bundled/other/13/4252/2947", "/bundled/via-lattea-slopes/99/1/1"] {
            XCTAssertNil(Map3DFiles.file(at: path), path)
        }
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
        let session = FakeServers.session()
        defer { FakeServers.replies = [:] }
        let french = Data(#"{"elevations": [2100, 2100, 2100, 2100, 2100]}"#.utf8)
        let sestriere = CLLocationCoordinate2D(latitude: 44.957, longitude: 6.879)
        let tignes = CLLocationCoordinate2D(latitude: 45.468, longitude: 6.906)
        let piedmont = try piedmontReply()

        FakeServers.replies = [FakeServers.piedmont: piedmont, FakeServers.ign: french]
        let inItaly = try await TerrainService.lookUp(sestriere, session: session)
        XCTAssertEqual(inItaly.height, 1906.6, accuracy: 0.1)

        // Piedmont says it has no data (-99)
        var outside = piedmont
        outside.replaceSubrange(outside.count - 4..<outside.count, with: [0, 0, 0xC6, 0xC2])
        FakeServers.replies[FakeServers.piedmont] = outside
        let inTignes = try await TerrainService.lookUp(tignes, session: session)
        XCTAssertEqual(inTignes.height, 2100)

        // Piedmont's server is down
        FakeServers.replies = [FakeServers.ign: french]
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

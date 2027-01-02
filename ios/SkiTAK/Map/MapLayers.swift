import CoreLocation
import Foundation

/// The map's layers: the same sources as the web dashboard's
/// (dashboard/src/components/map/mapLayers.ts), so both show the same map.
struct MapLayer: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    var tiles: [String] = []
    /// An .mbtiles file in the app, instead of tiles from a server
    var bundledFile: String?
    var minZoom = 0
    let maxZoom: Int
    let attribution: String
    var opacity = 1.0
}

enum MapLayers {

    // MARK: - Base maps: one at a time

    static let topo = MapLayer(
        id: "topo", name: "OpenTopoMap",
        detail: "Contours and paths, worldwide",
        tiles: ["a", "b", "c"].map { "https://\($0).tile.opentopomap.org/{z}/{x}/{y}.png" },
        maxZoom: 17,
        attribution: "© <a href=\"https://www.openstreetmap.org/copyright\">OpenStreetMap</a> contributors, SRTM, "
            + "<a href=\"https://opentopomap.org\">OpenTopoMap</a> (CC-BY-SA)"
    )
    // Their terms (operations.osmfoundation.org/policies/tiles): this exact
    // address, the credit always in view, and no bulk or offline downloads
    static let osm = MapLayer(
        id: "osm", name: "OpenStreetMap",
        detail: "Roads, paths and places, worldwide",
        tiles: ["https://tile.openstreetmap.org/{z}/{x}/{y}.png"],
        maxZoom: 19,
        attribution: "© <a href=\"https://www.openstreetmap.org/copyright\">OpenStreetMap</a> contributors"
    )
    static let ign = MapLayer(
        id: "ign", name: "IGN",
        detail: "The French national map, with contours. Blank abroad",
        tiles: ignTiles("GEOGRAPHICALGRIDSYSTEMS.PLANIGNV2"),
        maxZoom: 19, attribution: ignAttribution
    )
    static let satellite = MapLayer(
        id: "satellite", name: "Satellite",
        detail: "Aerial pictures, worldwide",
        tiles: ["https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}"],
        maxZoom: 19, attribution: "© Esri, Maxar, Earthstar Geographics"
    )
    /// Drawn by ios/tools/piste-map.py. It lies under every other map, so it
    /// shows wherever those can't load, and can be picked by itself.
    static let inApp = MapLayer(
        id: "in-app", name: "Piste map",
        detail: "Works without a signal. Tignes and the Milky Way only",
        bundledFile: "piste-map",
        minZoom: 10, maxZoom: 14,
        attribution: "© <a href=\"https://www.openstreetmap.org/copyright\">OpenStreetMap</a> contributors, "
            + "Overture Maps Foundation, IGN, Regione Piemonte (CC BY 4.0)"
    )
    static let bases = [inApp, topo, osm, ign, satellite]

    /// The base map for the place the map is looking at, until someone picks
    /// one: OpenStreetMap in a rough box around the UK and Ireland
    static func defaultBase(at place: CLLocationCoordinate2D) -> MapLayer {
        (49.8..<61).contains(place.latitude) && (-11..<1.8).contains(place.longitude) ? osm : topo
    }

    // MARK: - Overlays: drawn over any base map, bottom to top

    static let slopes = MapLayer(
        id: "slopes", name: "Slope angle",
        detail: "Shades slopes steeper than 30°. France and the Milky Way area",
        tiles: ignTiles("GEOGRAPHICALGRIDSYSTEMS.SLOPES.MOUNTAIN"),
        maxZoom: 16, attribution: ignAttribution, opacity: 0.5
    )
    /// The same for the Milky Way (Via Lattea) area, made by
    /// ios/tools/italian-slopes.py. It is in the app, so it works offline.
    static let italianSlopes = MapLayer(
        id: "slopes-italy", name: slopes.name, detail: slopes.detail,
        bundledFile: "via-lattea-slopes",
        minZoom: 8, maxZoom: 15,
        attribution: "Heights © Regione Piemonte (CC BY 4.0)", opacity: slopes.opacity
    )
    static let routes = MapLayer(
        id: "routes", name: "Ski touring",
        detail: "Ski touring and snowshoe routes (France only)",
        tiles: ignTiles("TRACES.RANDO.HIVERNALE"),
        minZoom: 6, maxZoom: 16, attribution: ignAttribution
    )
    // Their terms: no bulk downloads
    static let pistes = MapLayer(
        id: "pistes", name: "Pistes and lifts",
        detail: "Zoom in to see them",
        tiles: ["https://tiles.opensnowmap.org/pistes/{z}/{x}/{y}.png"],
        minZoom: 9, maxZoom: 18,
        attribution: "Pistes © <a href=\"https://www.openstreetmap.org/copyright\">OpenStreetMap</a>, "
            + "<a href=\"https://www.opensnowmap.org\">OpenSnowMap</a> (CC-BY-SA)"
    )
    static let overlays = [slopes, italianSlopes, routes, pistes]

    static func isVisible(_ layer: MapLayer, base: String, overlays: Set<String>) -> Bool {
        layer == inApp || layer.id == base || overlays.contains(layer.id)
    }

    /// The map doesn't say when its tiles fail. This asks for the headers of one,
    /// above Tignes, without using a saved copy.
    static func slopesCanLoad(session: URLSession = .shared) async -> Bool {
        let tile = slopes.tiles[0].replacingOccurrences(of: "{z}", with: "12")
            .replacingOccurrences(of: "{x}", with: "2126").replacingOccurrences(of: "{y}", with: "1465")
        var request = URLRequest(
            url: URL(string: tile)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5
        )
        request.httpMethod = "HEAD"
        let reply = try? await session.data(for: request).1 as? HTTPURLResponse
        return reply?.statusCode == 200
    }

    // MARK: - Style

    /// One style holding every layer. Switching layers only changes which are
    /// visible; tiles for hidden layers are not fetched.
    static func styleJSON(base: String, overlays visible: Set<String>) -> String {
        let style = Self.style(base: base, overlays: visible) { file in
            Bundle.main.path(forResource: file, ofType: "mbtiles").map { "mbtiles://\($0)" }
        }
        let data = try? JSONSerialization.data(withJSONObject: style)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    /// `bundledTiles` says where the map finds the tiles of a file in the app
    static func style(
        base: String, overlays visible: Set<String>, bundledTiles: (String) -> String?
    ) -> [String: Any] {
        var sources: [String: Any] = [:]
        var layers: [[String: Any]] = []
        for layer in bases + overlays {
            var source: [String: Any] = [
                "type": "raster",
                "tileSize": 256,
                "minzoom": layer.minZoom,
                "maxzoom": layer.maxZoom,
                "attribution": layer.attribution,
            ]
            if let file = layer.bundledFile {
                guard let tiles = bundledTiles(file) else { continue }
                source[tiles.hasPrefix("mbtiles:") ? "url" : "tiles"] = tiles.hasPrefix("mbtiles:") ? tiles : [tiles]
            } else {
                source["tiles"] = layer.tiles
            }
            sources[layer.id] = source
            layers.append([
                "id": layer.id,
                "type": "raster",
                "source": layer.id,
                "layout": ["visibility": isVisible(layer, base: base, overlays: visible) ? "visible" : "none"],
                "paint": ["raster-opacity": layer.opacity],
            ])
        }
        sources[MapLine.source] = ["type": "geojson", "data": MapLine.features([])]
        return ["version": 8, "sources": sources, "layers": layers + MapLine.layers]
    }

    // Free, keyless layers from IGN, France's mapping agency
    private static let ignAttribution = "© <a href=\"https://cartes.gouv.fr\">IGN</a>"

    private static func ignTiles(_ layer: String) -> [String] {
        ["https://data.geopf.fr/wmts?SERVICE=WMTS&REQUEST=GetTile&VERSION=1.0.0"
            + "&LAYER=\(layer)&STYLE=normal&FORMAT=image/png"
            + "&TILEMATRIXSET=PM&TILEMATRIX={z}&TILECOL={x}&TILEROW={y}"]
    }
}

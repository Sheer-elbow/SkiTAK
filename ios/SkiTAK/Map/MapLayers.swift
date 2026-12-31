import Foundation

/// The map's layers: the same sources as the web dashboard's
/// (dashboard/src/components/map/mapLayers.ts), so both show the same map.
struct MapLayer: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    let tiles: [String]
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
    static let ign = MapLayer(
        id: "ign", name: "IGN",
        detail: "The French national map, with contours",
        tiles: ignTiles("GEOGRAPHICALGRIDSYSTEMS.PLANIGNV2"),
        maxZoom: 19, attribution: ignAttribution
    )
    static let satellite = MapLayer(
        id: "satellite", name: "Satellite",
        detail: "Aerial pictures, worldwide",
        tiles: ["https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/{z}/{y}/{x}"],
        maxZoom: 19, attribution: "© Esri, Maxar, Earthstar Geographics"
    )
    static let bases = [topo, ign, satellite]

    // MARK: - Overlays: drawn over any base map, bottom to top

    static let slopes = MapLayer(
        id: "slopes", name: "Slope angle",
        detail: "Shades slopes steeper than 30° (France only)",
        tiles: ignTiles("GEOGRAPHICALGRIDSYSTEMS.SLOPES.MOUNTAIN"),
        maxZoom: 16, attribution: ignAttribution, opacity: 0.5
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
    static let overlays = [slopes, routes, pistes]

    // MARK: - Style

    /// One style holding every layer. Switching layers only changes which are
    /// visible; tiles for hidden layers are not fetched.
    static func styleJSON(base: String, overlays visible: Set<String>) -> String {
        var sources: [String: Any] = [:]
        var layers: [[String: Any]] = []
        for layer in bases + overlays {
            sources[layer.id] = [
                "type": "raster",
                "tiles": layer.tiles,
                "tileSize": 256,
                "minzoom": layer.minZoom,
                "maxzoom": layer.maxZoom,
                "attribution": layer.attribution,
            ] as [String: Any]
            layers.append([
                "id": layer.id,
                "type": "raster",
                "source": layer.id,
                "layout": ["visibility": layer.id == base || visible.contains(layer.id) ? "visible" : "none"],
                "paint": ["raster-opacity": layer.opacity],
            ])
        }
        let style: [String: Any] = ["version": 8, "sources": sources, "layers": layers]
        let data = try? JSONSerialization.data(withJSONObject: style)
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    // Free, keyless layers from IGN, France's mapping agency
    private static let ignAttribution = "© <a href=\"https://cartes.gouv.fr\">IGN</a>"

    private static func ignTiles(_ layer: String) -> [String] {
        ["https://data.geopf.fr/wmts?SERVICE=WMTS&REQUEST=GetTile&VERSION=1.0.0"
            + "&LAYER=\(layer)&STYLE=normal&FORMAT=image/png"
            + "&TILEMATRIXSET=PM&TILEMATRIX={z}&TILECOL={x}&TILEROW={y}"]
    }
}

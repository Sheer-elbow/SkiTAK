import Foundation

/// A route as the map draws it. Both maps take the same lines and styles.
struct MapLine: Equatable {
    let id: String
    let points: [RoutePoint]
    let isSelected: Bool

    static let source = "lines"
    /// The layer to look in for a tapped line
    static let layer = "lines"

    /// A white edge, so that it shows on any map, and a green spot at the start
    static let layers: [[String: Any]] = [
        [
            "id": "lines-edge", "type": "line", "source": source,
            "layout": ["line-cap": "round", "line-join": "round"],
            "paint": ["line-color": "#ffffff", "line-width": ["+", ["get", "width"], 3]],
        ],
        [
            "id": layer, "type": "line", "source": source,
            "layout": ["line-cap": "round", "line-join": "round"],
            "paint": ["line-color": ["to-color", ["get", "colour"]], "line-width": ["get", "width"]],
        ],
        [
            "id": "lines-start", "type": "circle", "source": source,
            "filter": ["==", ["geometry-type"], "Point"],
            "paint": [
                "circle-color": "#22c55e", "circle-radius": 5,
                "circle-stroke-color": "#ffffff", "circle-stroke-width": 2,
            ],
        ],
    ]

    /// As GeoJSON, without the routes' names
    static func features(_ lines: [MapLine]) -> [String: Any] {
        func feature(_ type: String, _ coordinates: Any, _ properties: [String: Any]) -> [String: Any] {
            ["type": "Feature", "properties": properties, "geometry": ["type": type, "coordinates": coordinates]]
        }
        return ["type": "FeatureCollection", "features": lines.flatMap { line -> [[String: Any]] in
            let places = line.points.map { [$0.longitude, $0.latitude] }
            guard places.count > 1 else { return [] }
            return [
                feature("LineString", places, [
                    "id": line.id, "colour": RouteLine.colour(of: line.id), "width": line.isSelected ? 6 : 4,
                ]),
                feature("Point", places[0], [:]),
            ]
        }]
    }

    static func json(_ lines: [MapLine]) -> Data {
        (try? JSONSerialization.data(withJSONObject: features(lines))) ?? Data()
    }
}

import CoreLocation
import Foundation

struct RoutePoint: Codable, Hashable {
    var latitude: Double
    var longitude: Double
    /// In metres, if known
    var height: Int?

    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    /// Nil if it isn't a place on the map, which stops at 85° and crashes past 90°
    init?(latitude: Double?, longitude: Double?, height: Double? = nil) {
        guard let latitude, let longitude, abs(latitude) <= 85, abs(longitude) <= 180 else { return nil }
        self.latitude = latitude
        self.longitude = longitude
        self.height = height.flatMap { (-500...9000).contains($0) ? Int($0.rounded()) : nil }
    }
}

/// Reading, measuring and writing routes. The website does the same
/// (dashboard/src/lib/routes.ts), so the server never gets the files.
enum RouteLine {

    enum FileError: LocalizedError {
        case tooBig, notGPX, empty

        var errorDescription: String? {
            switch self {
            case .tooBig: return "That file is over 5 MB"
            case .notGPX: return "That isn't a GPX file"
            case .empty:  return "There is no route in that file"
            }
        }
    }

    static let maxFile = 5 * 1024 * 1024
    static let maxPoints = 400  // server/skitak/routes.py

    private static let colours = ["#d6249f", "#ea580c", "#7c3aed", "#0e7490"]  // not those of pistes

    static func colour(of id: String) -> String {
        colours[(Int(id.prefix(2), radix: 16) ?? 0) % colours.count]
    }

    // MARK: - Between the app and the server: "lat,lon,height lat,lon,height"

    static func text(_ points: [RoutePoint]) -> String {
        points.map { point in
            [degrees(point.latitude), degrees(point.longitude), point.height.map(String.init)]
                .compactMap { $0 }.joined(separator: ",")
        }.joined(separator: " ")
    }

    /// Nil if any of it is wrong
    static func points(in text: String) -> [RoutePoint]? {
        let points = text.split(separator: " ").map { point -> RoutePoint? in
            let numbers = point.split(separator: ",").map { Double($0) }
            guard (2...3).contains(numbers.count) else { return nil }
            return RoutePoint(latitude: numbers[0], longitude: numbers[1], height: numbers.count > 2 ? numbers[2] : nil)
        }
        guard (2...maxPoints).contains(points.count), !points.contains(nil) else { return nil }
        return points.compactMap { $0 }
    }

    /// To about a metre, with a decimal point whatever the phone's region
    private static func degrees(_ value: Double) -> String {
        String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    // MARK: - Files

    /// Only the name and the line are kept: no times, heart rates or anything else
    static func read(_ file: URL) throws -> (name: String, points: [RoutePoint]) {
        // Files that stay in iCloud or another app are lent to this one
        let isLent = file.startAccessingSecurityScopedResource()
        defer { if isLent { file.stopAccessingSecurityScopedResource() } }
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxFile
        else { throw FileError.tooBig }
        return try read(Data(contentsOf: file), fileName: file.deletingPathExtension().lastPathComponent)
    }

    static func read(_ data: Data, fileName: String) throws -> (name: String, points: [RoutePoint]) {
        guard data.count <= maxFile else { throw FileError.tooBig }
        let reader = GPXReader()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true  // some apps write <gpx:trkpt>
        parser.delegate = reader
        guard parser.parse(), reader.isGPX else { throw FileError.notGPX }
        guard var points = ["trkpt", "rtept", "wpt"].compactMap({ reader.points[$0] }).first(where: { $0.count > 1 })
        else { throw FileError.empty }
        points = thinned(points)
        let name = reader.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (String((name.isEmpty ? fileName : name).prefix(ShareStore.maxNameLength)), points)
    }

    /// A file that Garmin, Strava, Komoot and most map apps read. It doesn't say who made the route.
    static func gpx(name: String, points: [RoutePoint]) -> String {
        let line = points.map { point in
            "<trkpt lat=\"\(degrees(point.latitude))\" lon=\"\(degrees(point.longitude))\">"
                + (point.height.map { "<ele>\($0)</ele>" } ?? "") + "</trkpt>"
        }.joined(separator: "\n")
        return "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            + "<gpx version=\"1.1\" creator=\"SkiTAK\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n"
            + "<trk><name>\(CoTBuilder.escape(name))</name><trkseg>\n\(line)\n</trkseg></trk>\n</gpx>\n"
    }

    // MARK: - Measuring

    /// "2.6 km · 465 m down", with heights only if every point has one
    static func describe(_ points: [RoutePoint]) -> String {
        var distance = 0.0, up = 0, down = 0
        var level = points.first?.height ?? 0
        for (index, (from, to)) in zip(points, points.dropFirst()).enumerated() {
            let across = cos((from.latitude + to.latitude) / 2 * .pi / 180)
            distance += 111_195 * hypot(to.latitude - from.latitude, (to.longitude - from.longitude) * across)
            // Small ups and downs are mostly GPS error
            let height = to.height ?? level
            if abs(height - level) >= 10 || index == points.count - 2 {
                if height > level { up += height - level } else { down += level - height }
                level = height
            }
        }
        var parts = [Distance.text(distance)]
        if points.allSatisfy({ $0.height != nil }) {
            if down > 0 { parts.append("\(down) m down") }
            if up > 0 { parts.append("\(up) m up") }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Fewer points

    static func thinned(_ points: [RoutePoint]) -> [RoutePoint] {
        // The next step can take the square of this, so very long ones are first cut evenly
        let step = points.count / 20_000 + 1
        var fewer = step == 1 ? points : points.indices.filter { $0 % step == 0 }.map { points[$0] } + points.suffix(1)
        var metres = 3.0
        while fewer.count > maxPoints {
            fewer = thin(fewer, metres: metres)
            metres *= 1.5
        }
        return fewer
    }

    /// Leaves out points within so many metres of the line without them (Douglas-Peucker)
    private static func thin(_ points: [RoutePoint], metres: Double) -> [RoutePoint] {
        let across = cos(points[0].latitude * .pi / 180)
        let flat = points.map { (x: $0.longitude * 111_320 * across, y: $0.latitude * 111_320) }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var parts = [(0, points.count - 1)]
        while let (from, to) = parts.popLast() {
            let (a, b) = (flat[from], flat[to])
            let length2 = (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)
            var furthest = metres, index = 0
            for i in from + 1..<max(to, from + 1) {
                let p = flat[i]
                let along = length2 == 0
                    ? 0 : max(0, min(1, ((p.x - a.x) * (b.x - a.x) + (p.y - a.y) * (b.y - a.y)) / length2))
                let away = hypot(p.x - a.x - along * (b.x - a.x), p.y - a.y - along * (b.y - a.y))
                if away > furthest { (furthest, index) = (away, i) }
            }
            if index > 0 {
                keep[index] = true
                parts += [(from, index), (index, to)]
            }
        }
        return points.indices.filter { keep[$0] }.map { points[$0] }
    }
}

private final class GPXReader: NSObject, XMLParserDelegate {
    var isGPX = false
    var name = ""
    /// By the kind of point: of a track, of a route, or on its own
    var points: [String: [RoutePoint]] = [:]

    private var path: [String] = []
    private var place: (latitude: Double?, longitude: Double?) = (nil, nil)
    private var text = ""
    private var height: Double?

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        if path.isEmpty {
            guard name == "gpx" else { return parser.abortParsing() }
            isGPX = true
        }
        path.append(name)
        text = ""
        if ["trkpt", "rtept", "wpt"].contains(name) {
            place = (attributes["lat"].flatMap { Double($0) }, attributes["lon"].flatMap { Double($0) })
            height = nil
        }
    }

    func parser(_ parser: XMLParser, foundCharacters characters: String) {
        if ["name", "ele"].contains(path.last), text.utf8.count < 1000 { text += characters }
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
    ) {
        path.removeLast()
        switch name {
        case "ele":
            height = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        case "name" where self.name.isEmpty && ["trk", "rte", "metadata"].contains(path.last):
            self.name = text
        case "trkpt", "rtept", "wpt":
            if let point = RoutePoint(latitude: place.latitude, longitude: place.longitude, height: height) {
                points[name, default: []].append(point)
            }
        default:
            break
        }
        text = ""
    }

    // GPX never defines its own entities. Files that do are made to fill the
    // memory or to read other files, so stop before any is used.
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?
    ) {
        parser.abortParsing()
    }
}

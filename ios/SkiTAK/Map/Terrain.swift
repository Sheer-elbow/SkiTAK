import CoreLocation
import Foundation

/// Height and slope at a point.
struct Terrain: Equatable {
    let height: Double
    let slope: Double
    /// The compass direction the slope faces (downhill)
    let aspect: Double

    /// Which band of the French slope map this falls in, if any
    var band: SlopeBand? { SlopeBand.all.last { slope >= $0.from } }

    /// Below this, which way a slope faces is mostly noise
    var isNearlyFlat: Bool { slope < 5 }

    var facing: String { Self.compassPoint(aspect) }

    static func compassPoint(_ degrees: Double) -> String {
        let names = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"]
        return names[Int((degrees / 45).rounded()) % 8]
    }

    /// Slope from the heights at the point and `spacing` metres to each side
    init(centre: Double, north: Double, south: Double, east: Double, west: Double, spacing: Double) {
        let eastward = (east - west) / (2 * spacing)
        let northward = (north - south) / (2 * spacing)
        height = centre
        slope = atan(hypot(eastward, northward)) * 180 / .pi
        let downhill = atan2(-eastward, -northward) * 180 / .pi
        aspect = downhill < 0 ? downhill + 360 : downhill
    }
}

/// Bands and colours of IGN's slope-angle layer
struct SlopeBand: Equatable, Identifiable {
    let from: Double
    let name: String
    let colour: UInt32

    var id: Double { from }

    static let all = [
        SlopeBand(from: 30, name: "30–35°", colour: 0xF1E70B),
        SlopeBand(from: 35, name: "35–40°", colour: 0xF86F21),
        SlopeBand(from: 40, name: "40–45°", colour: 0xF80000),
        SlopeBand(from: 45, name: "over 45°", colour: 0xCB87BA),
    ]
}

enum TerrainError: LocalizedError {
    case unreachable
    case notCovered

    var errorDescription: String? {
        switch self {
        case .unreachable: return "Couldn't get the height. This needs a signal for now."
        case .notCovered:  return "No height data here. It covers France and Piedmont only."
        }
    }
}

/// Looks up heights from two free national surveys that need no key: IGN's
/// for France (RGE ALTI, at most 5 requests a second) and Piedmont's.
enum TerrainService {

    /// Half of 25 m, the grid the official slope map uses
    static let spacing = 12.5

    static func lookUp(
        _ point: CLLocationCoordinate2D, session: URLSession = .shared
    ) async throws -> Terrain {
        guard PiedmontHeights.mayCover(point) else {
            return try parse(try await fetch(url(for: point), session))
        }
        // Near the border, ask both. IGN's data runs on into Italy but is
        // coarser there; Piedmont's stops at the border.
        async let french = fetch(url(for: point), session)
        do {
            return try PiedmontHeights.parse(try await fetch(PiedmontHeights.url(for: point), session))
        } catch let error where !(error is CancellationError) {
            return try parse(try await french)
        }
    }

    private static func fetch(_ url: URL, _ session: URLSession) async throws -> Data {
        do {
            let (body, response) = try await session.data(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw TerrainError.unreachable }
            return body
        } catch let error where (error as? URLError)?.code == .cancelled || error is CancellationError {
            throw CancellationError()
        } catch {
            throw TerrainError.unreachable
        }
    }

    static func url(for point: CLLocationCoordinate2D) -> URL {
        let north = spacing / 111_132
        let east = spacing / (111_320 * cos(point.latitude * .pi / 180))
        // Centre, north, south, east, west
        let offsets = [(0, 0), (north, 0), (-north, 0), (0, east), (0, -east)]
        func list(_ values: [Double]) -> String {
            values.map { String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), $0) }
                .joined(separator: "|")
        }
        var components = URLComponents(
            string: "https://data.geopf.fr/altimetrie/1.0/calcul/alti/rest/elevation.json"
        )!
        components.queryItems = [
            URLQueryItem(name: "lon", value: list(offsets.map { point.longitude + $0.1 })),
            URLQueryItem(name: "lat", value: list(offsets.map { point.latitude + $0.0 })),
            URLQueryItem(name: "resource", value: "ign_rge_alti_wld"),
            URLQueryItem(name: "delimiter", value: "|"),
            URLQueryItem(name: "zonly", value: "true"),
        ]
        return components.url!
    }

    static func parse(_ data: Data) throws -> Terrain {
        struct Reply: Decodable { let elevations: [Double] }
        guard let heights = try? JSONDecoder().decode(Reply.self, from: data).elevations,
              heights.count == 5 else { throw TerrainError.unreachable }
        // -99999 means outside the survey
        guard heights.allSatisfy({ $0 > -1000 }) else { throw TerrainError.notCovered }
        return Terrain(
            centre: heights[0], north: heights[1], south: heights[2],
            east: heights[3], west: heights[4], spacing: spacing
        )
    }
}

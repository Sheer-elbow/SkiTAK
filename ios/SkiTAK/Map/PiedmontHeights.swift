import CoreLocation
import Foundation

/// Heights in Piedmont, Italy, from the region's 5 m survey (RIPRESA AEREA ICE
/// 2009-2011 - DTM 5, Regione Piemonte, CC BY 4.0). The service returns a small
/// picture whose nine pixels are the heights around the point.
enum PiedmontHeights {

    static func mayCover(_ point: CLLocationCoordinate2D) -> Bool {
        (44.0...46.5).contains(point.latitude) && (6.6...9.3).contains(point.longitude)
    }

    static func url(for point: CLLocationCoordinate2D) -> URL {
        // Three pixels each way, `spacing` apart, the middle one on the point
        let north = 1.5 * TerrainService.spacing / 111_132
        let east = 1.5 * TerrainService.spacing / (111_320 * cos(point.latitude * .pi / 180))
        let box = [
            point.longitude - east, point.latitude - north,
            point.longitude + east, point.latitude + north,
        ].map { String(format: "%.7f", locale: Locale(identifier: "en_US_POSIX"), $0) }

        var components = URLComponents(
            string: "https://geomap.reteunitaria.piemonte.it/ws/taims/rp-01/taimsdtmwcs/wcs_ice_2009_2011_dtm"
        )!
        components.queryItems = [
            URLQueryItem(name: "service", value: "WCS"),
            URLQueryItem(name: "version", value: "1.0.0"),
            URLQueryItem(name: "request", value: "GetCoverage"),
            URLQueryItem(name: "coverage", value: "DTM"),
            URLQueryItem(name: "crs", value: "EPSG:4326"),
            URLQueryItem(name: "bbox", value: box.joined(separator: ",")),
            URLQueryItem(name: "width", value: "3"),
            URLQueryItem(name: "height", value: "3"),
            URLQueryItem(name: "format", value: "GEOTIFF_16"),
            URLQueryItem(name: "interpolation", value: "bilinear"),
        ]
        return components.url!
    }

    static func parse(_ data: Data) throws -> Terrain {
        guard let heights = pixels(ofTIFF: [UInt8](data)), heights.count == 9 else {
            throw TerrainError.unreachable
        }
        // -99 means outside the survey, and nowhere in Piedmont is below 50 m
        guard heights.allSatisfy({ $0 > 50 }) else { throw TerrainError.notCovered }
        return Terrain(
            centre: heights[4], north: heights[1], south: heights[7],
            east: heights[5], west: heights[3], spacing: TerrainService.spacing
        )
    }

    /// Reads the one kind of TIFF the service sends: uncompressed 32-bit
    /// floats, least significant byte first. Anything else gives nil.
    private static func pixels(ofTIFF bytes: [UInt8]) -> [Double]? {
        func number(at offset: Int, size: Int) -> Int? {
            guard offset >= 0, offset + size <= bytes.count else { return nil }
            return (0..<size).reversed().reduce(0) { $0 << 8 | Int(bytes[offset + $1]) }
        }
        guard number(at: 0, size: 2) == 0x4949, number(at: 2, size: 2) == 42,
              let directory = number(at: 4, size: 4),
              let entries = number(at: directory, size: 2) else { return nil }

        var fields: [Int: Int] = [:]
        for index in 0..<entries {
            let entry = directory + 2 + index * 12
            guard let tag = number(at: entry, size: 2), let type = number(at: entry + 2, size: 2),
                  let count = number(at: entry + 4, size: 4) else { return nil }
            if count == 1 { fields[tag] = number(at: entry + 8, size: type == 3 ? 2 : 4) }
        }
        let (width, height, bits, compression, start, format) = (256, 257, 258, 259, 273, 339)
        guard fields[bits] == 32, fields[format] == 3, fields[compression] == 1,
              let columns = fields[width], let rows = fields[height], let first = fields[start],
              (1...16).contains(columns), (1...16).contains(rows) else { return nil }

        var values: [Double] = []
        for index in 0..<(columns * rows) {
            guard let raw = number(at: first + index * 4, size: 4) else { return nil }
            values.append(Double(Float(bitPattern: UInt32(raw))))
        }
        return values
    }
}

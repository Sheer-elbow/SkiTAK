import CoreGraphics
import Foundation
import ImageIO

/// Heights along a route, from the 3D map's in the app, so they work without signal
enum RouteHeights {

    /// Adds them if they are known for every point: around the ski areas
    static func add(to points: [RoutePoint]) -> [RoutePoint] {
        guard points.contains(where: { $0.height == nil }) else { return points }
        var tiles: [String: [UInt8]] = [:]
        var found = points
        for index in found.indices {
            let size = 8192.0  // tiles across the world at zoom 13
            let x = (found[index].longitude + 180) / 360 * size
            let y = (1 - asinh(tan(found[index].latitude * .pi / 180)) / .pi) / 2 * size
            let path = "/heights/13/\(Int(x))/\(Int(y)).webp"
            guard let tile = tiles[path] ?? pixels(of: path) else { return points }
            tiles[path] = tile
            let at = 4 * (Int(y.truncatingRemainder(dividingBy: 1) * 256) * 256
                + Int(x.truncatingRemainder(dividingBy: 1) * 256))
            found[index].height = Int(
                (Double(tile[at]) * 256 + Double(tile[at + 1]) + Double(tile[at + 2]) / 256 - 32768).rounded()
            )
        }
        return found
    }

    /// Red, green, blue and an unused byte for each
    private static func pixels(of path: String) -> [UInt8]? {
        guard let data = Map3DFiles.file(at: path)?.data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let colours = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: 256 * 256 * 4)
        let isDrawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 1024,
                space: colours, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.interpolationQuality = .none
            context.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
            return true
        }
        return isDrawn ? bytes : nil
    }
}

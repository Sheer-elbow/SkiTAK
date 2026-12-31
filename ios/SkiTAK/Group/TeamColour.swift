import SwiftUI

/// TAK's team colours, as the web dashboard draws them
enum TeamColour {
    static func colour(named name: String) -> UIColor {
        UIColor(rgb: values[name.lowercased()] ?? 0x9CA3AF)
    }

    private static let values: [String: UInt32] = [
        "cyan": 0x06B6D4, "blue": 0x3B82F6, "green": 0x22C55E, "yellow": 0xEAB308,
        "orange": 0xF97316, "red": 0xEF4444, "maroon": 0x9F1239, "purple": 0xA855F7,
        "white": 0xE5E7EB, "magenta": 0xD946EF, "dark blue": 0x1D4ED8, "teal": 0x0D9488,
        "dark green": 0x15803D, "brown": 0x92400E,
    ]
}

extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat(rgb >> 16 & 0xFF) / 255,
            green: CGFloat(rgb >> 8 & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

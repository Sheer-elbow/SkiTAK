import CoreLocation
import SwiftUI

/// Wording shared by the map's status button and the Status screen

extension CoTClient.ConnectionState {
    var colour: Color {
        switch self {
        case .connected:    return .green
        case .connecting:   return .yellow
        case .disconnected: return .gray
        case .failed:       return .orange
        }
    }

    func label(isSharing: Bool) -> String {
        switch self {
        case .connected:    return "Live"
        case .connecting:   return "Connecting…"
        case .disconnected: return isSharing ? "Offline" : "Paused"
        case .failed:       return "Retrying"
        }
    }
}

extension LocationManager {
    var accuracyLabel: String {
        guard let fix = location else { return "Waiting for a position" }
        let accuracy = Distance.text(fix.horizontalAccuracy)
        let age = Int(Date().timeIntervalSince(fix.timestamp))
        if age < 15 { return "Within \(accuracy)" }
        return "Within \(accuracy), " + (age < 120 ? "\(age) s ago" : "\(age / 60) min ago")
    }

    var warning: String? {
        switch authorizationStatus {
        case .denied, .restricted:
            return "Location is off for SkiTAK. Tap to open Settings."
        case .authorizedAlways, .authorizedWhenInUse:
            return isPrecise
                ? nil
                : "Precise Location is off, so your position may be miles out. Tap to open Settings."
        default:
            return nil
        }
    }

    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

enum Distance {
    /// "35 m", "1.2 km"
    static func text(_ metres: Double) -> String {
        metres < 1000
            ? "\(Int(metres.rounded())) m"
            : (metres / 1000).formatted(.number.precision(.fractionLength(1))) + " km"
    }
}

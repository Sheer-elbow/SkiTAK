import CoreLocation
import Foundation
import UIKit

/// Builds Cursor-on-Target XML events from device state.
/// The XML is sent as a streaming CoT event over TCP/TLS to the server.
enum CoTBuilder {

    static let deviceUID: String = {
        // Stable per-device identifier, stored in UserDefaults on first launch
        let key = "skitak.device_uid"
        if let existing = UserDefaults.standard.string(forKey: key) { return existing }
        let uid = "SKITAK-IOS-\(UUID().uuidString)"
        UserDefaults.standard.set(uid, forKey: key)
        return uid
    }()

    /// CoT's value for "not known"
    private static let unknown = "9999999.0"

    // MARK: - Events

    /// Position update. `time` is when the fix was taken, so positions that
    /// were queued without signal still arrive with their true times.
    static func positionEvent(
        location: CLLocation,
        callsign: String,
        teamColor: String,
        batteryPercent: Int? = currentBatteryPercent()
    ) -> String {
        var track = ""
        if location.speed >= 0 { track += " speed=\"\(format(location.speed, 2))\"" }
        if location.course >= 0 { track += " course=\"\(format(location.course, 1))\"" }

        return event(
            uid: deviceUID, type: "a-f-G-U-C", how: "m-g",
            time: location.timestamp, staleAfter: 5 * 60,
            point: point(location),
            detail: identity(callsign: callsign, teamColor: teamColor)
                + "<track\(track)/>"
                + (batteryPercent.map { "<status battery=\"\($0)\"/>" } ?? "")
                + "<precisionlocation geopointsrc=\"GPS\" altsrc=\"GPS\"/>"
        )
    }

    /// Says who this device is when there is no GPS fix yet. The server takes
    /// a connection's identity from its first event, so that must never be an
    /// SOS, whose uid is different.
    static func helloWithoutFix(callsign: String, teamColor: String) -> String {
        event(
            uid: deviceUID, type: "a-f-G-U-C", how: "h-g-i-g-o",
            time: Date(), staleAfter: 5 * 60,
            point: noPoint,
            detail: identity(callsign: callsign, teamColor: teamColor)
        )
    }

    /// Emergency beacon — sent when SOS is triggered
    static func emergencyEvent(location: CLLocation, callsign: String) -> String {
        let name = escape(callsign)
        return event(
            uid: "\(deviceUID)-9-1-1", type: "b-a-o-tbl", how: "h-g",
            time: Date(), staleAfter: 10 * 60,
            point: point(location),
            detail: "<contact callsign=\"\(name)\"/>"
                + "<remarks>EMERGENCY — \(name) requires assistance</remarks>"
                + "<emergency type=\"911\">\(name)</emergency>"
        )
    }

    static func emergencyCancelEvent(location: CLLocation?, callsign: String) -> String {
        let name = escape(callsign)
        return event(
            uid: "\(deviceUID)-9-1-1", type: "b-a-o-can", how: "h-g",
            time: Date(), staleAfter: 60,
            point: location.map(point) ?? noPoint,
            detail: "<contact callsign=\"\(name)\"/><emergency cancel=\"true\">\(name)</emergency>"
        )
    }

    // MARK: - Pieces

    private static func event(
        uid: String, type: String, how: String,
        time: Date, staleAfter: TimeInterval,
        point: String, detail: String
    ) -> String {
        "<event version=\"2.0\" uid=\"\(uid)\" type=\"\(type)\" how=\"\(how)\""
            + " time=\"\(iso8601(time))\" start=\"\(iso8601(time))\""
            + " stale=\"\(iso8601(time.addingTimeInterval(staleAfter)))\">"
            + point + "<detail>\(detail)</detail></event>"
    }

    /// The server ignores positions at 0,0
    private static let noPoint =
        "<point lat=\"0.0\" lon=\"0.0\" hae=\"\(unknown)\" ce=\"\(unknown)\" le=\"\(unknown)\"/>"

    private static func point(_ location: CLLocation) -> String {
        // CoT heights are above the ellipsoid, not above sea level
        let hasHeight = location.verticalAccuracy > 0
        // (simulated positions only have the latter, and give 0 for the former)
        let height = location.ellipsoidalAltitude == 0 ? location.altitude : location.ellipsoidalAltitude
        let hae = hasHeight ? format(height, 1) : unknown
        let le = hasHeight ? format(location.verticalAccuracy, 1) : unknown
        return "<point lat=\"\(format(location.coordinate.latitude, 7))\""
            + " lon=\"\(format(location.coordinate.longitude, 7))\""
            + " hae=\"\(hae)\" ce=\"\(format(location.horizontalAccuracy, 1))\" le=\"\(le)\"/>"
    }

    private static func identity(callsign: String, teamColor: String) -> String {
        "<takv device=\"\(escape(UIDevice.current.model))\" platform=\"SkiTAK\""
            + " os=\"\(escape(UIDevice.current.systemVersion))\" version=\"\(escape(appVersion))\"/>"
            + "<contact callsign=\"\(escape(callsign))\" endpoint=\"*:-1:stcp\"/>"
            + "<__group name=\"\(escape(teamColor))\" role=\"Team Member\"/>"
    }

    private static let appVersion =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    private static func currentBatteryPercent() -> Int? {
        // batteryLevel is -1 until monitoring is on
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        return level >= 0 ? Int((level * 100).rounded()) : nil
    }

    /// Always uses a decimal point, whatever the phone's region settings
    private static func format(_ value: Double, _ places: Int) -> String {
        String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static func iso8601(_ date: Date) -> String {
        formatter.string(from: date)
    }
}

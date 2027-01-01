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

    // MARK: - Chat and shared points (server/skitak/sharing.py)

    static let syncType = "t-x-skitak"

    /// Asks the server for this phone's teams, and any chat and points it missed.
    /// Or only for some points' pictures.
    static func catchUpEvent(pictures: [String] = []) -> String {
        event(
            uid: "\(deviceUID)-catch-up", type: syncType, how: "h-g-i-g-o",
            time: Date(), staleAfter: 60, point: noPoint,
            detail: pictures.map { "<icon path=\"\(escape($0))\"/>" }.joined()
        )
    }

    /// Teams share the one room that every TAK app has
    static func messageEvent(_ text: String, to recipient: ShareStore.Recipient, callsign: String) -> String {
        let room: String, roomName: String
        switch recipient {
        case .team: (room, roomName) = ("All Chat Rooms", "All Chat Rooms")
        case .person(let uid, let name): (room, roomName) = (escape(uid), escape(name))
        }
        let id = UUID().uuidString
        let now = Date()
        return event(
            uid: "GeoChat.\(deviceUID).\(room).\(id)", type: "b-t-f", how: "h-g-i-g-o",
            time: now, staleAfter: shareFor, point: noPoint,
            detail: "<__chat parent=\"RootContactGroup\" groupOwner=\"false\" messageId=\"\(id)\""
                + " chatroom=\"\(roomName)\" id=\"\(room)\" senderCallsign=\"\(escape(callsign))\">"
                + "<chatgrp uid0=\"\(deviceUID)\" uid1=\"\(room)\" id=\"\(room)\"/></__chat>"
                + "<link uid=\"\(deviceUID)\" type=\"a-f-G-U-C\" relation=\"p-p\"/>"
                + "<remarks source=\"BAO.F.SkiTAK.\(deviceUID)\" to=\"\(room)\" time=\"\(iso8601(now))\">"
                + "\(escape(text))</remarks>"
                + destination(recipient)
        )
    }

    /// With a picture, or a yellow spot marker
    static func pointEvent(
        name: String, at coordinate: CLLocationCoordinate2D, icon: String? = nil,
        to team: ShareStore.Team, callsign: String
    ) -> String {
        let argb = icon == nil ? -256 : -1
        return event(
            uid: UUID().uuidString, type: icon == nil ? "b-m-p-s-m" : "a-u-G", how: "h-g-i-g-o",
            time: Date(), staleAfter: shareFor,
            point: "<point lat=\"\(format(coordinate.latitude, 7))\" lon=\"\(format(coordinate.longitude, 7))\""
                + " hae=\"\(unknown)\" ce=\"\(unknown)\" le=\"\(unknown)\"/>",
            detail: "<contact callsign=\"\(escape(name))\"/>"
                + "<link uid=\"\(deviceUID)\" type=\"a-f-G-U-C\" parent_callsign=\"\(escape(callsign))\""
                + " relation=\"p-p\"/>"
                + "<color argb=\"\(argb)\"/>"
                + "<usericon iconsetpath=\"\(escape(icon ?? "COT_MAPPING_SPOTMAP/b-m-p-s-m/-256"))\"/>"
                + "<archive/>" + destination(.team(team))
        )
    }

    static func removePointEvent(id: String) -> String {
        event(
            uid: UUID().uuidString, type: "t-x-d-d", how: "h-g-i-g-o",
            time: Date(), staleAfter: 10 * 60, point: noPoint,
            detail: "<link uid=\"\(escape(id))\" type=\"b-m-p-s-m\" relation=\"p-p\"/><__forcedelete/>"
        )
    }

    /// Asks the server to end someone's SOS for everyone (server/skitak/sos.py)
    static func clearSOSEvent(id: String) -> String {
        event(
            uid: UUID().uuidString, type: "t-x-skitak-clear-sos", how: "h-g-i-g-o",
            time: Date(), staleAfter: 10 * 60, point: noPoint,
            detail: "<link uid=\"\(escape(id))\" type=\"b-a-o-can\" relation=\"p-p\"/>"
        )
    }

    // MARK: - Routes (server/skitak/routes.py)

    static let routesType = "t-x-skitak-routes"

    static func saveRouteEvent(_ route: Route) -> String {
        routesEvent(
            "<save id=\"\(route.id)\" name=\"\(escape(route.name))\" public=\"\(route.isPublic ? 1 : 0)\""
                + " line=\"\(RouteLine.text(route.points))\">"
                + route.teams.map { "<team id=\"\(escape($0))\"/>" }.joined()
                + route.people.map { "<person id=\"\(escape($0))\"/>" }.joined() + "</save>"
        )
    }

    static func deleteRouteEvent(id: String) -> String { routesEvent("<delete id=\"\(id)\"/>") }

    static func askForRoutesEvent(having routes: [Route]) -> String {
        routesEvent("<ask/>" + routes.compactMap { route in
            route.version.map { "<has id=\"\(route.id)\" v=\"\(escape($0))\"/>" }
        }.joined())
    }

    private static func routesEvent(_ detail: String) -> String {
        event(
            uid: UUID().uuidString, type: routesType, how: "h-g-i-g-o",
            time: Date(), staleAfter: 10 * 60, point: noPoint, detail: detail
        )
    }

    // MARK: - Pieces

    /// As long as the server keeps them
    private static let shareFor: TimeInterval = 7 * 24 * 60 * 60

    /// __skitak asks the server to send this phone a copy, which confirms it
    private static func destination(_ recipient: ShareStore.Recipient) -> String {
        let dest: String
        switch recipient {
        case .team(let team): dest = team.id.isEmpty ? "" : "<dest group=\"\(escape(team.id))\"/>"
        case .person(let uid, _): dest = "<dest uid=\"\(escape(uid))\"/>"
        }
        return (dest.isEmpty ? "" : "<marti>\(dest)</marti>") + "<__skitak/>"
    }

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
        // Control characters, which can be pasted in, aren't allowed in XML
        text.filter { $0 == "\n" || !$0.unicodeScalars.contains { $0.value < 0x20 } }
            .replacingOccurrences(of: "&", with: "&amp;")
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

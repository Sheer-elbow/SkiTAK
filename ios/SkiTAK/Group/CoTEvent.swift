import CoreLocation
import Foundation

/// The parts of an incoming Cursor-on-Target event that the app uses.
struct CoTEvent {
    var uid = ""
    var type = ""
    var time = Date()
    var stale = Date()
    /// Nil when the sender didn't have a position (sent as 0,0)
    var coordinate: CLLocationCoordinate2D?
    var callsign: String?
    var teamColor: String?
    var speed: Double?
    var battery: Int?
    var isEmergency = false
    var cancelsEmergency = false
    var linkedUIDs: [String] = []

    // Chat and shared points
    var remarks: String?
    var isChat = false
    /// Who wrote a message or made a point: their phone's ID, and their name
    var creatorUID = ""
    var creator: String?
    var destinationGroup: String?
    var isDirect = false
    /// From the server's answer to `CoTBuilder.catchUpEvent`
    var teams: [ShareStore.Team] = []
    var itemUIDs: Set<String> = []
    /// Who still has an SOS out, and whether this phone may clear it. Nil from an older server.
    var openSOS: [String: Bool]?
    var iconChoices: [ShareStore.Icon] = []
    var pictures: [String: Data] = [:]
    private var usericon = ""
    /// A spot marker's colour, as TAK sends it: a signed 32-bit number
    var argb: Int?
    private var isDevice = false

    /// Where a marker's picture is, or nil for a spot. server/skitak/icons.py does the same.
    var icon: String? {
        if usericon.lowercased().hasSuffix(".png") { return usericon }
        return type.hasPrefix("a-") ? "COT_MAPPING_2525B/\(type.prefix(3))" : nil
    }

    /// A marker, as opposed to someone's phone or a pointer that keeps moving
    var isPlace: Bool {
        !isDevice && teamColor == nil && !type.hasPrefix("b-m-p-s-p-")
            && type.range(of: "^(b-m-p-|a-[a-z]-[A-Z])", options: .regularExpression) != nil
    }

    /// Someone in the group, as opposed to a marker or a message
    var isPerson: Bool { type.hasPrefix("a-f-") && callsign != nil && teamColor != nil }

    /// The sender of an SOS: TAK apps add "-9-1-1" to their own uid for it
    var senderUID: String {
        uid.hasSuffix("-9-1-1") ? String(uid.dropLast(6)) : uid
    }

    static func parse(_ xml: String) -> CoTEvent? {
        // The first event on a connection can follow an XML declaration
        guard let start = xml.range(of: "<event") else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: Data(xml[start.lowerBound...].utf8))
        parser.delegate = reader
        guard parser.parse(), !reader.event.uid.isEmpty else { return nil }
        return reader.event
    }

    /// TAK apps write between none and six decimals of a second
    static func date(_ text: String) -> Date? {
        let whole = text.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression)
        guard let date = formatter.date(from: whole) else { return nil }
        let fraction = text.range(of: "\\.\\d+", options: .regularExpression)
            .flatMap { Double("0" + text[$0]) } ?? 0
        return date.addingTimeInterval(fraction)
    }

    private static let formatter = ISO8601DateFormatter()

    private final class Reader: NSObject, XMLParserDelegate {
        var event = CoTEvent()
        private var isInRemarks = false
        private var hasStarted = false

        func parser(_ parser: XMLParser, foundCharacters text: String) {
            if isInRemarks { event.remarks = (event.remarks ?? "") + text }
        }

        func parser(
            _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
        ) {
            if name == "remarks" { isInRemarks = false }
        }

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            switch name {
            case "event":
                // Another inside it would be someone posing as its real sender
                guard !hasStarted else { return }
                hasStarted = true
                event.uid = attributes["uid"] ?? ""
                event.type = attributes["type"] ?? ""
                event.time = attributes["time"].flatMap(CoTEvent.date) ?? Date()
                event.stale = attributes["stale"].flatMap(CoTEvent.date)
                    ?? event.time.addingTimeInterval(5 * 60)
            case "point":
                guard let latitude = attributes["lat"].flatMap(Double.init),
                      let longitude = attributes["lon"].flatMap(Double.init),
                      latitude != 0 || longitude != 0,
                      // The map stops at 85° and crashes if asked to go past 90°
                      abs(latitude) <= 85, abs(longitude) <= 180 else { return }
                event.coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
            case "contact":
                event.callsign = attributes["callsign"]?.trimmingCharacters(in: .whitespaces)
                if attributes["endpoint"] != nil { event.isDevice = true }
            case "takv":
                event.isDevice = true
            case "__group":
                event.teamColor = attributes["name"]
            case "track":
                // "inf" is a number to Swift, and would crash the app when shown
                event.speed = attributes["speed"].flatMap(Double.init)
                    .flatMap { (0...500).contains($0) ? $0 : nil }
            case "status":
                event.battery = attributes["battery"].flatMap(Double.init)
                    .flatMap { (0...100).contains($0) ? Int($0) : nil }
            case "emergency":
                if attributes["cancel"]?.lowercased() == "true" {
                    event.cancelsEmergency = true
                } else {
                    event.isEmergency = true
                }
            case "link":
                if let uid = attributes["uid"] {
                    event.linkedUIDs.append(uid)
                    if event.creatorUID.isEmpty { event.creatorUID = uid }
                }
                if let name = attributes["parent_callsign"] { event.creator = name }
            case "creator":  // TAK Aware and ATAK
                if let uid = attributes["uid"] { event.creatorUID = uid }
                if let name = attributes["callsign"] { event.creator = name }
            case "__chat":
                event.isChat = event.type == "b-t-f"
                event.creator = attributes["senderCallsign"]
            case "chatgrp":
                event.creatorUID = attributes["uid0"] ?? ""
            case "remarks":
                isInRemarks = true
            case "dest":
                if let group = attributes["group"] {
                    event.destinationGroup = group
                    // Sent to each instructor's phone, so answers go to the sender
                    event.isDirect = group == "skitak-instructors"
                } else if attributes["uid"] != nil || attributes["callsign"] != nil {
                    event.isDirect = true
                }
            case "team":
                if let id = attributes["id"], let name = attributes["name"] {
                    event.teams.append(ShareStore.Team(id: id, name: name))
                }
            case "choice":
                if let path = attributes["path"], let name = attributes["name"] {
                    event.iconChoices.append(ShareStore.Icon(path: path, name: name))
                }
            case "icon":
                if let path = attributes["path"], let png = attributes["png"] {
                    event.pictures[path] = Data(base64Encoded: png)
                }
            case "usericon":
                event.usericon = attributes["iconsetpath"] ?? ""
            case "color":
                event.argb = attributes["argb"].flatMap { Int($0) }
            case "item":
                if let uid = attributes["uid"] { event.itemUIDs.insert(uid) }
            case "__sos" where event.type == CoTBuilder.syncType:  // only the server sends those
                event.openSOS = [:]
            case "sos":
                if let uid = attributes["uid"] { event.openSOS?[uid] = attributes["clear"] == "1" }
            default:
                break
            }
        }
    }
}

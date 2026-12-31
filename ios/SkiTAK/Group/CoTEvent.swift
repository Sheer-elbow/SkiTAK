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

        func parser(
            _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
            qualifiedName: String?, attributes: [String: String]
        ) {
            switch name {
            case "event":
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
                if let uid = attributes["uid"] { event.linkedUIDs.append(uid) }
            default:
                break
            }
        }
    }
}

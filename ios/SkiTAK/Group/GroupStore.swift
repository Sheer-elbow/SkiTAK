import CoreLocation
import Foundation

/// Where everyone else in the group is, from the events the server passes on.
/// The server sends someone's position when they next report it, so people
/// appear within about half a minute of joining, not at once.
final class GroupStore: ObservableObject {

    struct Person: Identifiable, Equatable {
        let id: String
        var callsign: String
        var teamColor: String
        var latitude: Double
        var longitude: Double
        var speed: Double?
        var battery: Int?
        var lastSeen: Date
        var stale: Date

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }

        /// Their position is too old to trust as where they are now
        func isOutOfDate(at now: Date) -> Bool { now > stale }
    }

    struct SOS: Identifiable, Equatable {
        let id: String
        let callsign: String
        /// Nil if it came without a position
        let latitude: Double?
        let longitude: Double?
        let time: Date

        /// It can arrive much later, to a phone that had no signal
        var sentAt: String { time.formatted(date: .omitted, time: .shortened) }

        var coordinate: CLLocationCoordinate2D? {
            guard let latitude, let longitude else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    @Published private(set) var people: [String: Person] = [:]
    @Published private(set) var alerts: [String: SOS] = [:]

    /// The SOSs that the server lets this phone clear for everyone
    @Published private(set) var clearable: Set<String> = []

    /// Called once for each new SOS from someone else
    var onSOS: ((SOS) -> Void)?

    /// Called with the time when someone cleared this phone's own SOS
    var onOwnSOSCleared: ((Date) -> Void)?

    private let ownUID: String

    init(ownUID: String = CoTBuilder.deviceUID) {
        self.ownUID = ownUID
    }

    func receive(_ xml: String) {
        guard let event = CoTEvent.parse(xml) else { return }
        if event.senderUID == ownUID {
            if event.cancelsEmergency { onOwnSOSCleared?(event.time) }
            return
        }

        if let open = event.openSOS {  // any other was cleared while out of signal
            alerts = alerts.filter { open[$0.key] != nil }
            clearable = Set(open.filter { $0.value }.keys)
        } else if event.type == "t-x-d-d" {  // someone's phone disconnected
            for uid in event.linkedUIDs { people[uid]?.stale = .distantPast }
        } else if event.cancelsEmergency {
            alerts[event.senderUID] = nil
        } else if event.isEmergency {
            receiveSOS(event)
        } else if event.isPerson, let coordinate = event.coordinate {
            // Positions saved without signal can arrive after newer ones
            if let known = people[event.uid], known.lastSeen > event.time { return }
            people[event.uid] = Person(
                id: event.uid,
                callsign: event.callsign ?? "",
                teamColor: event.teamColor ?? "",
                latitude: coordinate.latitude,
                longitude: coordinate.longitude,
                speed: event.speed,
                battery: event.battery,
                lastSeen: event.time,
                stale: event.stale
            )
        }
    }

    private func receiveSOS(_ event: CoTEvent) {
        let sender = event.senderUID
        let isNew = alerts[sender] == nil
        let sos = SOS(
            id: sender,
            callsign: event.callsign ?? people[sender]?.callsign ?? "Someone",
            latitude: event.coordinate?.latitude,
            longitude: event.coordinate?.longitude,
            time: event.time
        )
        alerts[sender] = sos
        if isNew { onSOS?(sos) }
    }

    /// For when the phone joins another group
    func removeAll() {
        people = [:]
        alerts = [:]
        clearable = []
    }
}

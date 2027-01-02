import Combine
import CoreLocation
import Foundation

/// Ties location, connection, chat and SOS together. It outlives any screen, so
/// sharing carries on while the phone is locked.
final class AppModel: ObservableObject {

    enum SOSState: Codable, Equatable {
        case idle
        case waitingForFix
        case waitingForSignal
        case sent(Date)
    }

    let location: LocationManager
    let cot: CoTClient
    let group: GroupStore
    let shared: ShareStore
    let routes: RouteStore

    @Published private(set) var isSharing: Bool
    /// Saved, so that an SOS can still be seen and cancelled after a restart
    @Published private(set) var sos: SOSState = .idle {
        didSet { defaults.set(try? JSONEncoder().encode(sos), forKey: Self.sosKey) }
    }

    private var keepsPositionFresh = false
    private static let sosKey = "skitak.sos"
    private let defaults: UserDefaults
    private var subscriptions = Set<AnyCancellable>()

    init(
        location: LocationManager = LocationManager(),
        cot: CoTClient = CoTClient(),
        group: GroupStore = GroupStore(),
        shared: ShareStore = ShareStore(),
        routes: RouteStore = RouteStore(),
        defaults: UserDefaults = .standard
    ) {
        self.location = location
        self.cot = cot
        self.group = group
        self.shared = shared
        self.routes = routes
        self.defaults = defaults
        isSharing = defaults.object(forKey: "skitak.sharing") as? Bool ?? true
        let saved = defaults.data(forKey: Self.sosKey)
            .flatMap { try? JSONDecoder().decode(SOSState.self, from: $0) } ?? .idle
        if cot.isSOSQueued {
            sos = .waitingForSignal
        } else if saved == .waitingForSignal {
            sos = .sent(Date())  // the server confirmed it just before the app closed
        } else {
            sos = saved
        }

        location.onPositionToSend = { [weak self] fix in
            guard let self, self.isSharing else { return }
            self.cot.sendPosition(fix)
        }
        location.onFix = { [weak self] fix in
            guard let self, self.sos == .waitingForFix else { return }
            self.sendSOS(at: fix)
        }
        cot.incomingCoT
            .sink { [weak group, weak shared, weak routes] xml in
                group?.receive(xml)
                shared?.receive(xml)
                routes?.receive(xml)
            }
            .store(in: &subscriptions)
        group.onSOS = { [weak cot, weak group] sos in
            cot?.catchUp()  // the answer says whether this phone may clear it
            // After a time without signal, one that was cleared since is followed at once by its cancelling
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard group?.alerts[sos.id] != nil else { return }
                NotificationManager.show(
                    title: "SOS from \(sos.callsign)",
                    body: "Sent at \(sos.sentAt). Open SkiTAK to see where they are."
                )
            }
        }

        group.onOwnSOSCleared = { [weak self] time in
            // Not if it was an earlier one that was cleared
            guard let self else { return }
            switch self.sos {
            case .sent(let sent) where time > sent: break
            case .waitingForSignal where self.cot.dropSOS(clearedAt: time): break
            default: return
            }
            self.sos = .idle
            NotificationManager.show(
                title: "Your SOS was cleared",
                body: "Your group was told that you are OK. If you still need help, send another."
            )
        }

        shared.onNew = { [weak shared] item in
            if item.kind == .message, shared?.isShowingChat == true { return }
            NotificationManager.show(
                title: item.kind == .message ? item.sender : "\(item.sender) shared a point",
                body: item.text,
                id: "shared"  // only the latest, so catching up isn't a flood
            )
        }

        shared.onMissingPictures = { [weak cot] in cot?.catchUp(pictures: $0) }

        routes.onAsk = { [weak cot] in cot?.ask($0) }
        routes.onNew = { route in
            NotificationManager.show(title: "\(route.by) shared a route", body: route.name, id: "routes")
        }

        // Joining a server empties the queue. An SOS that hadn't gone still
        // has to, so send it to the new group with the next fix.
        cot.$configuration
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                self.group.removeAll()
                self.shared.removeAll()
                self.routes.removeAll()
                switch self.sos {
                case .waitingForSignal: self.sos = .waitingForFix
                case .sent: self.sos = .idle
                case .idle, .waitingForFix: break
                }
            }
            .store(in: &subscriptions)
        // It leaves the queue once the server confirms that it has it
        cot.$isSOSQueued
            .removeDuplicates()
            .sink { [weak self] queued in
                guard let self, !queued, self.sos == .waitingForSignal else { return }
                self.sos = .sent(Date())
                NotificationManager.show(
                    title: "SOS sent to your group",
                    body: "SkiTAK does not contact mountain rescue. Call 112 if you need rescue."
                )
            }
            .store(in: &subscriptions)
        cot.$isUrgentQueued
            .removeDuplicates()
            .dropFirst()
            // Leave time for the last event to reach the server. `delay` would let
            // an earlier one's time running out cut off an event sent just now.
            .debounce(for: .seconds(5), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.stopIfPaused() }
            .store(in: &subscriptions)
    }

    var isEnrolled: Bool {
        cot.configuration != nil && CertificateManager.shared.hasIdentity
    }

    /// Called at launch, after joining, and whenever the app comes to the front.
    func resume() {
        guard isEnrolled else { return }
        if isSharing || sos == .waitingForFix { location.startTracking() }
        if isSharing || cot.isUrgentQueued { cot.connect() }
    }

    func setSharing(_ on: Bool) {
        isSharing = on
        defaults.set(on, forKey: "skitak.sharing")
        if on {
            resume()
        } else {
            stopIfPaused()
        }
    }

    /// For "Get help", which shows where you are even while paused. Nothing is sent.
    func keepPositionFresh(_ on: Bool) {
        keepsPositionFresh = on
        if on {
            location.startTracking()
        } else {
            stopIfPaused()
        }
    }

    /// While paused, only an SOS, its cancelling, or something shared keeps anything running
    private func stopIfPaused() {
        guard !isSharing, sos != .waitingForFix else { return }
        if !keepsPositionFresh { location.stopTracking() }
        if !cot.isUrgentQueued { cot.disconnect() }
    }

    // MARK: - Chat and shared points

    func sendMessage(_ text: String, to recipient: ShareStore.Recipient) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let callsign = cot.configuration?.callsign else { return }
        share(CoTBuilder.messageEvent(text, to: recipient, callsign: callsign), to: recipient)
    }

    func sharePoint(_ name: String, latitude: Double, longitude: Double, icon: String?, with team: ShareStore.Team) {
        guard let callsign = cot.configuration?.callsign else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ShareStore.maxNameLength)
        share(CoTBuilder.pointEvent(
            name: name.isEmpty ? "Point" : String(name),
            at: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
            icon: icon, to: team, callsign: callsign
        ), to: .team(team))
    }

    private func share(_ xml: String, to recipient: ShareStore.Recipient) {
        shared.addOwn(xml, to: recipient)
        cot.share(xml)
    }

    /// The server ignores a second copy, so this can't send it twice
    func sendAgain(_ item: ShareStore.Item) {
        if let xml = item.xml { cot.share(xml) }
    }

    func removePoint(_ item: ShareStore.Item) {
        shared.remove(item.id)
        cot.share(CoTBuilder.removePointEvent(id: item.id))
    }

    // MARK: - Routes

    /// Also to try again with one that the server hasn't confirmed
    func saveRoute(_ route: Route) { cot.share(routes.saveOwn(route)) }

    func deleteRoute(_ id: String) {
        routes.remove(id)
        cot.share(CoTBuilder.deleteRouteEvent(id: id))
    }

    // MARK: - SOS

    func triggerSOS() {
        setSharing(true)
        if let fix = location.location {
            sendSOS(at: fix)
        } else {
            sos = .waitingForFix
        }
    }

    private func sendSOS(at fix: CLLocation) {
        sos = .waitingForSignal
        cot.sendEmergency(location: fix)
    }

    func cancelSOS() {
        let mayHaveGone = sos != .waitingForFix
        sos = .idle
        if mayHaveGone {
            cot.cancelEmergency(location: location.location)
        } else {
            stopIfPaused()
        }
    }

    /// Someone else's, once they are known to be OK. It goes when the server agrees.
    func clearSOS(_ id: String) {
        cot.share(CoTBuilder.clearSOSEvent(id: id))
    }
}

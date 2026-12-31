import Combine
import CoreLocation
import Foundation

/// Ties location, connection and SOS together. It outlives any screen, so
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

    @Published private(set) var isSharing: Bool
    /// Saved, so that an SOS can still be seen and cancelled after a restart
    @Published private(set) var sos: SOSState = .idle {
        didSet { defaults.set(try? JSONEncoder().encode(sos), forKey: Self.sosKey) }
    }

    private static let sosKey = "skitak.sos"
    private let defaults: UserDefaults
    private var subscriptions = Set<AnyCancellable>()

    init(
        location: LocationManager = LocationManager(),
        cot: CoTClient = CoTClient(),
        group: GroupStore = GroupStore(),
        defaults: UserDefaults = .standard
    ) {
        self.location = location
        self.cot = cot
        self.group = group
        self.defaults = defaults
        isSharing = defaults.object(forKey: "skitak.sharing") as? Bool ?? true
        let saved = defaults.data(forKey: Self.sosKey)
            .flatMap { try? JSONDecoder().decode(SOSState.self, from: $0) } ?? .idle
        if cot.isSOSQueued {
            sos = .waitingForSignal
        } else if saved == .waitingForSignal {
            sos = .sent(Date())  // it went just before the app closed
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
            .sink { [weak group] xml in group?.receive(xml) }
            .store(in: &subscriptions)
        group.onSOS = { sos in
            NotificationManager.show(
                title: "SOS from \(sos.callsign)",
                body: "Open SkiTAK to see where they are."
            )
        }

        // Joining a server empties the queue. An SOS that hadn't gone still
        // has to, so send it to the new group with the next fix.
        cot.$configuration
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let self else { return }
                self.group.removeAll()
                switch self.sos {
                case .waitingForSignal: self.sos = .waitingForFix
                case .sent: self.sos = .idle
                case .idle, .waitingForFix: break
                }
            }
            .store(in: &subscriptions)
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
            // Leave time for the last event to reach the server
            .delay(for: .seconds(5), scheduler: DispatchQueue.main)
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

    /// While paused, only an SOS or its cancelling keeps anything running
    private func stopIfPaused() {
        guard !isSharing, sos != .waitingForFix else { return }
        location.stopTracking()
        if !cot.isUrgentQueued { cot.disconnect() }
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
}

import Combine
import CoreLocation
import Foundation

/// Ties location, connection and SOS together. It outlives any screen, so
/// sharing carries on while the phone is locked.
final class AppModel: ObservableObject {

    enum SOSState: Equatable {
        case idle
        case waitingForFix
        case waitingForSignal
        case sent(Date)
    }

    let location: LocationManager
    let cot: CoTClient

    @Published private(set) var isSharing: Bool
    @Published private(set) var sos: SOSState = .idle

    private let defaults: UserDefaults
    private var subscriptions = Set<AnyCancellable>()

    init(
        location: LocationManager = LocationManager(),
        cot: CoTClient = CoTClient(),
        defaults: UserDefaults = .standard
    ) {
        self.location = location
        self.cot = cot
        self.defaults = defaults
        isSharing = defaults.object(forKey: "skitak.sharing") as? Bool ?? true
        if cot.isEmergencyQueued { sos = .waitingForSignal }

        location.onPositionToSend = { [weak self] fix in
            guard let self, self.isSharing else { return }
            self.cot.sendPosition(fix)
        }
        location.onFix = { [weak self] fix in
            guard let self, self.sos == .waitingForFix else { return }
            self.sendSOS(at: fix)
        }
        cot.$isEmergencyQueued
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
    }

    var isEnrolled: Bool {
        cot.configuration != nil && CertificateManager.shared.hasIdentity
    }

    /// Called at launch, after joining, and whenever the app comes to the front.
    func resume() {
        guard isEnrolled, isSharing || sos != .idle else { return }
        location.startTracking()
        cot.connect()
    }

    func setSharing(_ on: Bool) {
        isSharing = on
        defaults.set(on, forKey: "skitak.sharing")
        if on {
            resume()
        } else {
            location.stopTracking()
            cot.disconnect()
        }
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
        if sos != .waitingForFix, let fix = location.location {
            cot.cancelEmergency(location: fix)
        }
        sos = .idle
    }
}

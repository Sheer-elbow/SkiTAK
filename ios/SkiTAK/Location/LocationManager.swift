import CoreLocation
import Combine

/// Wraps CLLocationManager and publishes location updates.
/// Background location is the reason this app exists as a native wrapper —
/// a web page stops updating GPS when the screen locks; this does not.
final class LocationManager: NSObject, ObservableObject {

    @Published private(set) var location: CLLocation?
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var isPrecise = true

    private let manager = CLLocationManager()
    private var wantsTracking = false
    private var sendPolicy = SendPolicy()

    /// Every usable fix, for an SOS that is waiting for one
    var onFix: ((CLLocation) -> Void)?
    /// Fixes worth sending to the group (see `SendPolicy`)
    var onPositionToSend: ((CLLocation) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        // No distance filter: someone standing still must keep reporting.
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
    }

    func startTracking() {
        wantsTracking = true
        if manager.authorizationStatus == .notDetermined {
            // Enough for the locked screen too: see startIfAllowed
            manager.requestWhenInUseAuthorization()
        } else {
            startIfAllowed()
        }
    }

    func stopTracking() {
        wantsTracking = false
        manager.stopUpdatingLocation()
    }

    private func startIfAllowed() {
        guard wantsTracking else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            // Tracking started on screen carries on with the screen locked
            // under either permission, given the location background mode.
            manager.allowsBackgroundLocationUpdates = true
            manager.startUpdatingLocation()
        default:
            break
        }
    }
}

extension LocationManager: CLLocationManagerDelegate {

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        for fix in locations where fix.horizontalAccuracy >= 0 {
            location = fix
            onFix?(fix)
            if sendPolicy.shouldSend(fix) {
                onPositionToSend?(fix)
            }
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        isPrecise = manager.accuracyAuthorization == .fullAccuracy
        startIfAllowed()
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("[Location] Error: \(error.localizedDescription)")
    }
}

import CoreLocation

/// Decides which GPS fixes are worth sending.
///
/// Moving: every 5 metres. Still: every 30 seconds, because the guide's map
/// treats a silent phone as offline. Poor fixes go out only when nothing
/// better has been sent for a minute; they carry their accuracy with them.
struct SendPolicy {
    var minimumDistance: CLLocationDistance = 5
    var stillInterval: TimeInterval = 30
    var poorAccuracy: CLLocationAccuracy = 100
    var poorInterval: TimeInterval = 60

    private(set) var lastSent: CLLocation?

    mutating func shouldSend(_ fix: CLLocation) -> Bool {
        guard fix.horizontalAccuracy >= 0 else { return false }
        if let last = lastSent {
            let elapsed = fix.timestamp.timeIntervalSince(last.timestamp)
            guard elapsed > 0 else { return false }
            if fix.horizontalAccuracy >= poorAccuracy {
                guard elapsed >= poorInterval else { return false }
            } else {
                guard elapsed >= stillInterval || fix.distance(from: last) >= minimumDistance else {
                    return false
                }
            }
        }
        lastSent = fix
        return true
    }
}

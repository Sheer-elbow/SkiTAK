import CoreLocation

/// Places to jump to on the map
struct SkiArea: Identifiable {
    let name: String
    let corners: [CLLocationCoordinate2D]

    var id: String { name }

    static let all = [
        SkiArea(name: "Tignes and Val d'Isère", corners: [
            CLLocationCoordinate2D(latitude: 45.405, longitude: 6.850),
            CLLocationCoordinate2D(latitude: 45.500, longitude: 7.030),
        ]),
        SkiArea(name: "Milky Way (Via Lattea)", corners: [
            CLLocationCoordinate2D(latitude: 44.905, longitude: 6.700),
            CLLocationCoordinate2D(latitude: 45.040, longitude: 6.950),
        ]),
    ]
}

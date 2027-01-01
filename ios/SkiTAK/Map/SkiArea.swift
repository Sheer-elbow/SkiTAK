import CoreLocation

/// Places to jump to on the map, and to show conditions for
struct SkiArea: Identifiable, Hashable {
    let name: String
    let south, west, north, east: Double
    /// High on the lifts: where the area's forecast is for
    let forecastPoint: ForecastPoint
    /// Where its snow is measured
    let snowStations: [SnowStation]
    /// Its region in the Italian avalanche service's bulletins, if it is in Italy
    var italianRegion: String?
    /// The official bulletin, in full
    let bulletinPage: URL

    var id: String { name }
    var corners: [CLLocationCoordinate2D] {
        [CLLocationCoordinate2D(latitude: south, longitude: west),
         CLLocationCoordinate2D(latitude: north, longitude: east)]
    }

    static let all = [
        SkiArea(
            name: "Tignes and Val d'Isère",
            south: 45.405, west: 6.850, north: 45.500, east: 7.030,
            forecastPoint: ForecastPoint(latitude: 45.4480, longitude: 6.9430, height: 2700),
            snowStations: [
                SnowStation(name: "Tignes", height: 2080, source: .meteoFrance("7904")),
                SnowStation(name: "Val d'Isère", height: 1854, source: .meteoFrance("7498")),
            ],
            bulletinPage: URL(string: "https://meteofrance.com/meteo-montagne/alpes-du-nord/risques-avalanche")!
        ),
        SkiArea(
            name: "Milky Way (Via Lattea)",
            south: 44.905, west: 6.700, north: 45.040, east: 6.950,
            forecastPoint: ForecastPoint(latitude: 44.9800, longitude: 6.8600, height: 2600),
            snowStations: [
                SnowStation(name: "Sestriere", height: 2016, source: .piedmont("262")),
                SnowStation(name: "Lago Pilone, Sauze d'Oulx", height: 2280, source: .piedmont("008")),
                SnowStation(name: "Colle Bercia, Cesana", height: 2200, source: .piedmont("257")),
                SnowStation(name: "Montgenèvre", height: 2134, source: .meteoFrance("7575")),
            ],
            // From the regions' official outlines, and checked against the
            // bulletin's own map. Don't go by the names in the bulletin: they
            // are from before 2022, when the numbers changed.
            italianRegion: "IT-21-TO-03",
            bulletinPage: URL(string: "https://bollettini.aineva.it/bulletin/latest?region=IT-21-TO-03")!
        ),
    ]
}

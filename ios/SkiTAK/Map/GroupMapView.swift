import CoreLocation
import MapLibre
import SwiftUI

/// What the person last tapped on the map
enum MapSelection: Equatable {
    case person(String)
    case point(latitude: Double, longitude: Double)
    case shared(String)
    case route(String)
}

/// A one-off instruction to move the map
struct CameraMove: Equatable {
    let id = UUID()
    let points: [CLLocationCoordinate2D]

    static func == (a: CameraMove, b: CameraMove) -> Bool { a.id == b.id }
}

/// Where the map is looking, kept so that the flat and 3D maps open at the same place
final class MapCamera {
    var center: CLLocationCoordinate2D?
    var zoom: Double?
    /// The last instruction followed
    var lastMove: CameraMove?
}

/// The map itself: tiles, the group, and this phone.
struct GroupMapView: UIViewRepresentable {

    /// Shown until the phone has a position: Tignes and Val d'Isère
    static let startingPoint = CLLocationCoordinate2D(latitude: 45.455, longitude: 6.925)

    let base: String
    let overlays: Set<String>
    let people: [GroupStore.Person]
    let alerts: [GroupStore.SOS]
    /// With their pictures, if they have one
    let points: [(ShareStore.Item, Data?)]
    let lines: [MapLine]
    /// While a route is being drawn, taps add and move its points and nothing else
    @Binding var draft: RouteDraft?
    let ownPosition: CLLocationCoordinate2D?
    let camera: MapCamera
    let cameraMove: CameraMove?
    let now: Date
    @Binding var selection: MapSelection?
    /// The base map that suits the place in view
    @Binding var localBase: String

    func makeUIView(context: Context) -> MLNMapView {
        let map = MLNMapView(
            frame: .zero, styleJSON: MapLayers.styleJSON(base: base, overlays: overlays)
        )
        map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        map.delegate = context.coordinator
        map.maximumZoomLevel = 18
        map.allowsTilting = false
        map.logoView.isHidden = true
        // The sources' credits must stay reachable
        map.attributionButtonPosition = .topLeft
        map.attributionButtonMargins = CGPoint(x: 12, y: 64)
        map.compassViewPosition = .topLeft
        map.compassViewMargins = CGPoint(x: 12, y: 100)
        map.setCenter(
            camera.center ?? ownPosition ?? Self.startingPoint,
            zoomLevel: camera.zoom ?? (ownPosition == nil ? 11 : 14), animated: false
        )
        map.accessibilityIdentifier = "map"

        let tap = UITapGestureRecognizer(
            target: context.coordinator, action: #selector(Coordinator.tapped)
        )
        for case let recogniser as UITapGestureRecognizer in map.gestureRecognizers ?? []
        where recogniser.numberOfTapsRequired > 1 {
            tap.require(toFail: recogniser)
            context.coordinator.doubleTaps.append(recogniser)
        }
        // Zooms by tapping, then pressing and sliding
        context.coordinator.doubleTaps += (map.gestureRecognizers ?? []).filter {
            (($0 as? UILongPressGestureRecognizer)?.numberOfTapsRequired ?? 0) > 0
        }
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        return map
    }

    func updateUIView(_ map: MLNMapView, context: Context) {
        context.coordinator.update(map, to: self)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    static let ownID = "own-position"
    static let pointID = "tapped-point"
    private static let draftID = "draft-"

    var isDrawing: Bool { draft?.isDrawing == true }

    func canTap(_ marker: String) -> Bool {
        isDrawing ? marker.hasPrefix(Self.draftID) : marker != Self.ownID && marker != Self.pointID
    }

    func tapped(marker id: String) {
        guard canTap(id) else { return }
        if isDrawing {
            if let index = Int(id.dropFirst(Self.draftID.count)) { draft?.tap(point: index) }
        } else if let appearance = markers()[id]?.1 {
            selection = appearance.isPlace ? .shared(id) : .person(id)
        }
    }

    /// `line` is a route's, if the tap was on one
    func tapped(_ place: CLLocationCoordinate2D, line: String?) {
        guard let point = RoutePoint(latitude: place.latitude, longitude: place.longitude) else { return }
        if isDrawing {
            draft?.tap(at: point)
        } else if let line {
            selection = .route(line)
        } else {
            selection = .point(latitude: place.latitude, longitude: place.longitude)
        }
    }

    func moved(to center: CLLocationCoordinate2D, zoom: Double) {
        camera.center = center
        camera.zoom = zoom
        let base = MapLayers.defaultBase(at: center).id
        // Later, because this can be called while SwiftUI is updating the view
        if base != localBase { DispatchQueue.main.async { localBase = base } }
    }

    func markers() -> [String: (CLLocationCoordinate2D, MarkerAppearance)] { Coordinator.markers(for: self) }

    // MARK: - Coordinator

    final class Coordinator: NSObject, MLNMapViewDelegate, UIGestureRecognizerDelegate {

        private var view: GroupMapView
        private var annotations: [String: MarkerAnnotation] = [:]
        private var shownLines: [MapLine] = []
        /// The map's own ways to zoom that begin with a tap
        var doubleTaps: [UIGestureRecognizer] = []

        init(_ view: GroupMapView) {
            self.view = view
        }

        func update(_ map: MLNMapView, to view: GroupMapView) {
            self.view = view
            // While drawing, two quick taps are two points. Pinching still zooms.
            for recogniser in doubleTaps where recogniser.isEnabled == view.isDrawing {
                recogniser.isEnabled = !view.isDrawing
            }
            if let style = map.style {
                showLayers(in: style)
                if view.lines != shownLines { showLines(in: style) }
            }
            showMarkers(on: map)
            if let move = view.cameraMove, move != view.camera.lastMove {
                view.camera.lastMove = move
                go(to: move.points, on: map)
            }
        }

        func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
            showLayers(in: style)
            showLines(in: style)
        }

        private func showLines(in style: MLNStyle) {
            guard let source = style.source(withIdentifier: MapLine.source) as? MLNShapeSource,
                  let shape = try? MLNShape(data: MapLine.json(view.lines), encoding: String.Encoding.utf8.rawValue)
            else { return }
            source.shape = shape
            shownLines = view.lines
        }

        func mapView(_ mapView: MLNMapView, regionDidChangeAnimated animated: Bool) {
            view.moved(to: mapView.centerCoordinate, zoom: mapView.zoomLevel)
        }

        private func showLayers(in style: MLNStyle) {
            for layer in MapLayers.bases + MapLayers.overlays {
                guard let shown = style.layer(withIdentifier: layer.id) else { continue }
                let isVisible = MapLayers.isVisible(layer, base: view.base, overlays: view.overlays)
                if shown.isVisible != isVisible { shown.isVisible = isVisible }
            }
        }

        private func go(to points: [CLLocationCoordinate2D], on map: MLNMapView) {
            guard let first = points.first else { return }
            guard points.count > 1 else {
                map.setCenter(first, zoomLevel: max(map.zoomLevel, 14), animated: true)
                return
            }
            let latitudes = points.map(\.latitude), longitudes = points.map(\.longitude)
            let margin = 0.002  // don't zoom right in on people standing together
            let bounds = MLNCoordinateBounds(
                sw: CLLocationCoordinate2D(
                    latitude: latitudes.min()! - margin, longitude: longitudes.min()! - margin
                ),
                ne: CLLocationCoordinate2D(
                    latitude: latitudes.max()! + margin, longitude: longitudes.max()! + margin
                )
            )
            map.setVisibleCoordinateBounds(
                bounds, edgePadding: UIEdgeInsets(top: 130, left: 50, bottom: 180, right: 70),
                animated: true, completionHandler: nil
            )
        }

        // MARK: Markers

        /// Everything to mark, by ID
        static func markers(for view: GroupMapView) -> [String: (CLLocationCoordinate2D, MarkerAppearance)] {
            var wanted: [String: (CLLocationCoordinate2D, MarkerAppearance)] = [:]
            let inTrouble = Set(view.alerts.map(\.id))
            for person in view.people {
                wanted[person.id] = (person.coordinate, MarkerAppearance(
                    label: person.callsign,
                    colour: TeamColour.colour(named: person.teamColor),
                    isFaded: person.isOutOfDate(at: view.now) && !inTrouble.contains(person.id),
                    isSOS: inTrouble.contains(person.id),
                    isSelected: view.selection == .person(person.id)
                ))
            }
            // An SOS from someone who hasn't sent a position otherwise
            for alert in view.alerts where wanted[alert.id] == nil {
                guard let coordinate = alert.coordinate else { continue }
                wanted[alert.id] = (coordinate, MarkerAppearance(
                    label: alert.callsign, colour: .systemRed, isFaded: false, isSOS: true,
                    isSelected: view.selection == .person(alert.id)
                ))
            }
            for (point, picture) in view.points where wanted[point.id] == nil {
                wanted[point.id] = (point.coordinate, MarkerAppearance(
                    label: point.text,
                    colour: UIColor(rgb: point.argb.map { UInt32(truncatingIfNeeded: $0) } ?? 0xF59E0B),
                    isFaded: !point.isConfirmed, isSOS: false,
                    isSelected: view.selection == .shared(point.id), isPlace: true, picture: picture
                ))
            }
            if let own = view.ownPosition {
                wanted[GroupMapView.ownID] = (own, MarkerAppearance(
                    label: "You", colour: .systemBlue, isFaded: false, isSOS: false, isSelected: false
                ))
            }
            if view.isDrawing, let draft = view.draft {
                for (index, point) in draft.route.points.enumerated() {
                    wanted["\(GroupMapView.draftID)\(index)"] = (point.coordinate, MarkerAppearance(
                        label: "", colour: UIColor(rgb: index == 0 ? 0x22C55E : 0x1F2937), isFaded: false, isSOS: false,
                        isSelected: draft.picked == index, name: "Route point \(index + 1)"
                    ))
                }
            } else if case .point(let latitude, let longitude)? = view.selection {
                wanted[GroupMapView.pointID] = (
                    CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                    MarkerAppearance(label: "", colour: .black, isFaded: false, isSOS: false, isSelected: true)
                )
            }

            return wanted
        }

        private func showMarkers(on map: MLNMapView) {
            let wanted = view.markers()
            for (id, annotation) in annotations where wanted[id] == nil {
                map.removeAnnotation(annotation)
                annotations[id] = nil
            }
            for (id, (coordinate, appearance)) in wanted {
                if let annotation = annotations[id] {
                    if annotation.coordinate.latitude != coordinate.latitude
                        || annotation.coordinate.longitude != coordinate.longitude {
                        annotation.coordinate = coordinate
                    }
                    if annotation.appearance != appearance {
                        annotation.appearance = appearance
                        (map.view(for: annotation) as? MarkerView)?.show(appearance)
                    }
                } else {
                    let annotation = MarkerAnnotation(id: id, appearance: appearance)
                    annotation.coordinate = coordinate
                    annotations[id] = annotation
                    map.addAnnotation(annotation)
                }
            }
        }

        func mapView(_ mapView: MLNMapView, viewFor annotation: MLNAnnotation) -> MLNAnnotationView? {
            guard let annotation = annotation as? MarkerAnnotation else { return nil }
            let marker = mapView.dequeueReusableAnnotationView(withIdentifier: MarkerView.reuseID) as? MarkerView
                ?? MarkerView(reuseIdentifier: MarkerView.reuseID)
            marker.show(annotation.appearance)
            return marker
        }

        // MARK: Taps

        /// The map has its own tap for selecting markers; ours must still fire
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            other is UITapGestureRecognizer
        }

        func mapView(_ mapView: MLNMapView, didSelect annotation: MLNAnnotation) {
            mapView.deselectAnnotation(annotation, animated: false)
        }

        @objc func tapped(_ recogniser: UITapGestureRecognizer) {
            guard let map = recogniser.view as? MLNMapView else { return }
            let tap = recogniser.location(in: map)
            let nearest = annotations.values
                .filter { view.canTap($0.id) }
                .map { annotation -> (MarkerAnnotation, CGFloat) in
                    let place = map.convert(annotation.coordinate, toPointTo: map)
                    return (annotation, hypot(place.x - tap.x, place.y - tap.y))
                }
                .min { $0.1 < $1.1 }
            if let nearest, nearest.1 < 32 {
                view.tapped(marker: nearest.0.id)
            } else {
                let line = map.visibleFeatures(
                    in: CGRect(x: tap.x - 12, y: tap.y - 12, width: 24, height: 24),
                    styleLayerIdentifiers: [MapLine.layer]
                ).first?.attribute(forKey: "id") as? String
                view.tapped(map.convert(tap, toCoordinateFrom: map), line: line)
            }
        }
    }
}

// MARK: - Markers

struct MarkerAppearance: Equatable {
    let label: String
    let colour: UIColor
    let isFaded: Bool
    let isSOS: Bool
    let isSelected: Bool
    /// Drawn as its picture or as a ringed spot, so that it isn't taken for a person
    var isPlace = false
    var picture: Data?
    /// For VoiceOver, if there is no label
    var name = "Chosen point"
}

private final class MarkerAnnotation: MLNPointAnnotation {
    let id: String
    var appearance: MarkerAppearance

    init(id: String, appearance: MarkerAppearance) {
        self.id = id
        self.appearance = appearance
        super.init()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }
}

/// A dot on the exact position, with the name underneath
final class MarkerView: MLNAnnotationView {
    static let reuseID = "marker"

    private let dot = UIView()
    private let icon = UIImageView()
    private let name = UILabel()

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        frame = CGRect(x: 0, y: 0, width: 130, height: 48)
        centerOffset = CGVector(dx: 0, dy: 10)  // puts the dot, not the middle, on the spot
        isUserInteractionEnabled = false        // the map handles taps
        dot.layer.borderColor = UIColor.white.cgColor
        dot.layer.shadowOpacity = 0.5
        dot.layer.shadowRadius = 2
        dot.layer.shadowOffset = .zero
        name.font = .systemFont(ofSize: 12, weight: .semibold)
        name.textColor = .white
        name.textAlignment = .center
        name.layer.cornerRadius = 4
        name.clipsToBounds = true
        icon.contentMode = .scaleAspectFit
        icon.layer.shadowOpacity = 0.5
        icon.layer.shadowRadius = 2
        icon.layer.shadowOffset = .zero
        addSubview(dot)
        addSubview(icon)
        addSubview(name)
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(_ appearance: MarkerAppearance) {
        let size: CGFloat = appearance.isSOS || appearance.isSelected ? 24 : 18
        dot.isHidden = appearance.isPlace
        icon.isHidden = !appearance.isPlace
        icon.image = appearance.picture.flatMap(UIImage.init(data:)) ?? UIImage(systemName: "circle.inset.filled")
        icon.tintColor = appearance.colour
        let iconSize: CGFloat = appearance.isSelected ? 34 : 26
        icon.frame = CGRect(x: bounds.midX - iconSize / 2, y: 14 - iconSize / 2, width: iconSize, height: iconSize)
        dot.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        dot.center = CGPoint(x: bounds.midX, y: 14)
        dot.layer.cornerRadius = size / 2
        dot.layer.borderWidth = appearance.isSelected ? 4 : 2.5
        dot.backgroundColor = appearance.isSOS ? .systemRed : appearance.colour

        let text = appearance.isSOS ? "SOS \(appearance.label)" : appearance.label
        name.isHidden = text.isEmpty
        name.text = text
        name.backgroundColor = appearance.isSOS ? .systemRed : UIColor.black.withAlphaComponent(0.7)
        let width = min(name.intrinsicContentSize.width + 10, bounds.width)
        name.frame = CGRect(x: (bounds.width - width) / 2, y: 29, width: width, height: 18)

        alpha = appearance.isFaded ? 0.5 : 1
        accessibilityLabel = text.isEmpty ? appearance.name : text
    }
}

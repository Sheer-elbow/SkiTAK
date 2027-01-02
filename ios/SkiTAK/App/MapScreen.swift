import CoreLocation
import SwiftUI

/// The main screen: the map, with everything else on top of it.
struct MapScreen: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var locationManager: LocationManager
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var group: GroupStore
    @EnvironmentObject var shared: ShareStore
    @EnvironmentObject var routes: RouteStore
    @EnvironmentObject var deepLinkHandler: DeepLinkHandler

    /// Empty until someone picks a map
    @AppStorage("skitak.map.base") private var pickedBase = ""
    @State private var localBase = MapLayers.defaultBase(at: GroupMapView.startingPoint).id
    @AppStorage("skitak.map.slopes") private var showsSlopes = false
    @AppStorage("skitak.map.routes") private var showsRoutes = false
    @AppStorage("skitak.map.pistes") private var showsPistes = true

    @State private var selection: MapSelection?
    @State private var cameraMove: CameraMove?
    @State private var camera = MapCamera()
    @State private var is3D = false
    @State private var has3DFailed = false
    @State private var canLoadSlopes = true
    /// A new number makes a new map, in the same place, which asks for every tile again
    @State private var mapNumber = 0
    @State private var hasFoundSelf = false
    @State private var sheet: Sheet?

    private enum Sheet: Identifiable {
        case chat, routes, layers, conditions, status
        var id: Self { self }
    }

    var body: some View {
        ZStack {
            // Redrawn regularly so that old positions fade by themselves
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                let map = GroupMapView(
                    base: base,
                    overlays: overlays,
                    people: Array(group.people.values),
                    alerts: Array(group.alerts.values),
                    points: shared.points.map { ($0, shared.picture($0.icon)) },
                    lines: lines,
                    draft: $routes.draft,
                    ownPosition: ownPosition,
                    camera: camera,
                    cameraMove: cameraMove,
                    now: timeline.date,
                    selection: $selection,
                    localBase: $localBase
                )
                if is3D {
                    Map3DView(map: map) {
                        is3D = false
                        has3DFailed = true
                    }
                    .id(mapNumber)
                } else {
                    map.id(mapNumber)
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 10) {
                HStack(alignment: .top) {
                    statusButton
                    Spacer()
                    SOSButton()  // also once an SOS is sent, for the position and 112
                }
                notices
                Spacer()
                OpenStreetMapCredit()  // always, as the map in the app shows wherever another can't load
                if showsSlopes {
                    if isInUK {
                        notice("No slope colours in the UK. The ground may still be steep.", on: .orange)
                    } else {
                        SlopeLegend(canLoad: canLoadSlopes).task { await checkSlopes() }
                    }
                }
                if isDrawing {
                    DrawPanel { sheet = .routes }
                } else if let selection {
                    SelectionCard(
                        selection: selection, onShow: show,
                        onEdit: { route in
                            routes.draft = RouteDraft(route: route)
                            sheet = .routes
                        },
                        onClose: { self.selection = nil }
                    )
                }
                SOSPanel()
                mapButtons
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .onAppear(perform: findSelf)
        .onChange(of: locationManager.location) { findSelf() }
        .onChange(of: routes.hasOpenedFile, initial: true) { _, hasOpened in
            guard hasOpened else { return }
            routes.hasOpenedFile = false
            sheet = .routes
        }
        .sheet(item: $sheet, content: content)
    }

    @ViewBuilder
    private func content(of sheet: Sheet) -> some View {
        switch sheet {
        case .chat: ChatView()
        case .routes: RoutesView(onShow: show)
        case .conditions: ConditionsSheet()
        case .status: StatusView()
        case .layers:
            LayersSheet(
                base: Binding(get: { base }, set: { pickedBase = $0 }),
                slopes: $showsSlopes, routes: $showsRoutes, pistes: $showsPistes
            ) { area in
                cameraMove = CameraMove(points: area.corners)
            }
            .presentationDetents([.medium, .large])
        }
    }

    // MARK: - State

    private var base: String { pickedBase.isEmpty ? localBase : pickedBase }

    /// Roughly: where OpenStreetMap is the default
    private var isInUK: Bool { localBase == MapLayers.osm.id }

    private var overlays: Set<String> {
        var shown: Set<String> = []
        // Without them, 3D in the UK keeps its hill shading
        if showsSlopes, !isInUK { shown.formUnion([MapLayers.slopes.id, MapLayers.italianSlopes.id]) }
        if showsRoutes { shown.insert(MapLayers.routes.id) }
        if showsPistes { shown.insert(MapLayers.pistes.id) }
        return shown
    }

    private var isDrawing: Bool { routes.draft?.isDrawing == true }

    private var lines: [MapLine] {
        let drawn = isDrawing ? [routes.draft?.route].compactMap { $0 } : []
        return (routes.shown.filter { $0.id != drawn.first?.id } + drawn).map { route in
            MapLine(id: route.id, points: route.points, isSelected: !isDrawing && selection == .route(route.id))
        }
    }

    private func show(_ route: Route) {
        sheet = nil
        routes.show(route.id, true)
        selection = .route(route.id)
        cameraMove = CameraMove(points: route.points.map(\.coordinate))
    }

    private var ownPosition: CLLocationCoordinate2D? { locationManager.location?.coordinate }

    /// Go to the phone's position once, the first time there is one
    private func findSelf() {
        guard !hasFoundSelf, let ownPosition else { return }
        hasFoundSelf = true
        cameraMove = CameraMove(points: [ownPosition])
    }

    /// Runs while the slope colours are on. Tiles that failed don't come back by
    /// themselves for a long time, so the warning stays until a new map has had
    /// time to load them.
    @MainActor private func checkSlopes() async {
        while !Task.isCancelled {
            let canLoad = await MapLayers.slopesCanLoad()
            guard !Task.isCancelled else { return }
            if !canLoad {
                canLoadSlopes = false
            } else if !canLoadSlopes {
                mapNumber += 1
                try? await Task.sleep(for: .seconds(8))
                // Still there, or was it lost again meanwhile?
                let canStillLoad = await MapLayers.slopesCanLoad()
                guard !Task.isCancelled else { return }
                canLoadSlopes = canStillLoad
            }
            try? await Task.sleep(for: .seconds(5))
        }
    }

    private func showEveryone() {
        let points = group.people.values.map(\.coordinate) + [ownPosition].compactMap { $0 }
        if !points.isEmpty { cameraMove = CameraMove(points: points) }
    }

    // MARK: - Pieces

    private var statusButton: some View {
        Button { sheet = .status } label: {
            HStack(spacing: 8) {
                Circle().fill(cotClient.connectionState.colour).frame(width: 10, height: 10)
                Text(cotClient.connectionState.label(isSharing: model.isSharing))
                    .fontWeight(.semibold)
                Text(group.people.isEmpty ? "Just you" : "\(group.people.count) others")
                    .foregroundStyle(.secondary)
            }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(.regularMaterial, in: Capsule())
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("status")
    }

    /// Along the bottom, within reach of the thumb that holds the phone
    private var mapButtons: some View {
        HStack(spacing: 0) {
            mapButton("bubble.left.and.bubble.right", "Chat", "Chat") { sheet = .chat }
                .overlay(alignment: .top) {
                    if shared.unreadCount > 0 {
                        Text("\(shared.unreadCount)")
                            .font(.caption.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.red, in: Capsule())
                            .offset(x: 16, y: 4)
                            .allowsHitTesting(false)
                            .accessibilityLabel("\(shared.unreadCount) unread")
                    }
                }
            mapButton("location", "Me", "Show my position") {
                if let ownPosition { cameraMove = CameraMove(points: [ownPosition]) }
            }
            mapButton("person.2", "Group", "Show everyone", action: showEveryone)
            mapButton("point.topleft.down.to.point.bottomright.curvepath", "Routes", "Routes") { sheet = .routes }
                .disabled(isDrawing)
                .opacity(isDrawing ? 0.4 : 1)
            mapButton("square.3.layers.3d", "Layers", "Map layers") { sheet = .layers }
            mapButton(is3D ? "map" : "mountain.2", is3D ? "2D" : "3D", is3D ? "Show flat map" : "Show in 3D") {
                is3D.toggle()
                has3DFailed = false
            }
            mapButton("cloud.snow", "Weather", "Weather and avalanche") { sheet = .conditions }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private func mapButton(
        _ icon: String, _ word: String, _ label: String, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 20)).frame(height: 24)
                Text(word).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 62)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var notices: some View {
        ForEach(group.alerts.values.sorted { $0.time < $1.time }) { alert in
            Button {
                selection = .person(alert.id)
                if let coordinate = alert.coordinate { cameraMove = CameraMove(points: [coordinate]) }
            } label: {
                notice("SOS from \(alert.callsign) at \(alert.sentAt). Tap to see where.", on: .red)
            }
        }
        if has3DFailed {
            Button { has3DFailed = false } label: { notice("The 3D map stopped, so this is the flat one.", on: .orange) }
        }
        if let error = deepLinkHandler.enrollmentError {
            notice(error, on: .orange)
        }
        if model.isSharing, let warning = locationManager.warning {
            Button { LocationManager.openSettings() } label: { notice(warning, on: .orange) }
        }
    }

    private func notice(_ text: String, on colour: Color) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .foregroundStyle(colour == .red ? .white : .black)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(colour, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// OpenStreetMap's terms want this in view, not only behind the map's (i) button
private struct OpenStreetMapCredit: View {
    var body: some View {
        Link("© OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
            .font(.caption2)
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.regularMaterial, in: Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// What the slope colours mean, and what they don't
private struct SlopeLegend: View {
    let canLoad: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                ForEach(SlopeBand.all) { band in
                    HStack(spacing: 4) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color(UIColor(rgb: band.colour)))
                            .frame(width: 12, height: 12)
                        Text(band.name)
                    }
                }
            }
            if canLoad {
                Text("Steepness only, not a sign that a slope is safe.")
                    .foregroundStyle(.secondary)
            } else {
                Label("No connection, so colours may be missing. A slope without colour may still be steep.",
                      systemImage: "exclamationmark.triangle.fill")
                    .fontWeight(.semibold)
                    .accessibilityIdentifier("slopes-missing")
            }
        }
        .font(.caption)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
    }
}

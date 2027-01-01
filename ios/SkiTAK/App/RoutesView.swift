import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let gpx = UTType(importedAs: "com.topografix.gpx", conformingTo: .xml)
}

/// Routes to show, draw, upload and share. Also where one is named and its viewers chosen.
struct RoutesView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var routes: RouteStore

    let onShow: (Route) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var tab = Tab.mine
    @State private var isPickingFile = false

    private enum Tab: String, CaseIterable {
        case mine = "Mine", shared = "Shared", everyone = "Public"
    }

    var body: some View {
        NavigationStack {
            if let draft = routes.draft, !draft.isDrawing {
                RouteForm(route: draft.route, isDrawn: draft.isDrawn, onSaved: onShow).id(draft.route.id)
            } else {
                list
            }
        }
        // Closed without saving: back to the drawing, if there is one
        .onDisappear {
            guard let draft = routes.draft, !draft.isDrawing else { return }
            if draft.isDrawn { routes.draft?.isDrawing = true } else { routes.draft = nil }
        }
    }

    private var list: some View {
        List {
            Section {
                Button("Draw a route", systemImage: "pencil.line") {
                    var draft = RouteDraft.new()
                    (draft.isDrawn, draft.isDrawing) = (true, true)
                    routes.draft = draft
                    dismiss()
                }
                Button("Upload a GPX file", systemImage: "square.and.arrow.down") { isPickingFile = true }
                if let error = routes.fileError { Text(error).foregroundStyle(.orange) }
            } footer: {
                if !model.isSharing {
                    Text("You're paused. Your routes will be saved, but new ones only arrive while you share your location.")
                }
            }
            Section {
                Picker("Routes", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .listRowSeparator(.hidden)
                if listed.isEmpty { Text("No routes yet").foregroundStyle(.secondary) }
                ForEach(listed) { route in
                    Button { onShow(route) } label: { row(route) }.foregroundStyle(.primary)
                }
            } footer: {
                Text("Routes stay on this phone, so you can see them without signal.")
            }
        }
        .navigationTitle("Routes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
        .onAppear { routes.ask() }  // in case the teams have changed
        .onDisappear { routes.fileError = nil }
        .fileImporter(
            isPresented: $isPickingFile,
            allowedContentTypes: [.gpx, .xml, UTType(filenameExtension: "gpx")].compactMap { $0 }
        ) { result in
            if case .success(let file) = result { routes.open(file) }
        }
    }

    private var listed: [Route] {
        routes.routes.filter { route in
            switch tab {
            case .mine: return route.isOwn
            case .shared: return !route.isOwn && !route.to.isEmpty
            case .everyone: return route.isPublic
            }
        }
    }

    private func row(_ route: Route) -> some View {
        HStack(spacing: 12) {
            Image(systemName: route.isShown ? "circle.fill" : "circle")
                .foregroundStyle(Color(uiColor: UIColor(rgb: UInt32(RouteLine.colour(of: route.id).dropFirst(), radix: 16) ?? 0)))
                .accessibilityLabel(route.isShown ? "On the map" : "Not on the map")
            VStack(alignment: .leading, spacing: 2) {
                Text(route.name).fontWeight(.semibold)
                Text(RouteLine.describe(route.points)).font(.subheadline).foregroundStyle(.secondary)
                Text(route.isConfirmed ? route.audience : "Not saved on the server yet")
                    .font(.subheadline)
                    .foregroundStyle(route.isConfirmed ? Color.secondary : .orange)
            }
        }
    }
}

/// The name of a route and who can see it
private struct RouteForm: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var routes: RouteStore
    @Environment(\.dismiss) private var dismiss

    private enum Viewers { case me, chosen, everyone }

    private let isDrawn: Bool
    private let onSaved: (Route) -> Void
    @State private var route: Route
    @State private var viewers: Viewers

    init(route: Route, isDrawn: Bool, onSaved: @escaping (Route) -> Void) {
        self.isDrawn = isDrawn
        self.onSaved = onSaved
        _route = State(initialValue: route)
        _viewers = State(
            initialValue: route.isPublic ? .everyone : route.teams.isEmpty && route.people.isEmpty ? .me : .chosen
        )
    }

    var body: some View {
        Form {
            Section {
                TextField("Name, such as Morning loop", text: $route.name)
                    .onChange(of: route.name) { _, new in
                        if new.count > ShareStore.maxNameLength {
                            route.name = String(new.prefix(ShareStore.maxNameLength))
                        }
                    }
            } footer: {
                Text(RouteLine.describe(route.points))
            }
            Section {
                Picker("Who can see it", selection: $viewers) {
                    Text("Only me").tag(Viewers.me)
                    Text("People and teams I choose").tag(Viewers.chosen)
                    Text("Public: everyone on SkiTAK").tag(Viewers.everyone)
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Who can see it")
            } footer: {
                if viewers == .everyone { Text("Your name is shown with it.") }
            }
            if viewers == .chosen {
                if routes.teams.isEmpty && routes.people.isEmpty {
                    Text("You can choose once this phone has connected and the server has sent your teams.")
                        .foregroundStyle(.secondary)
                }
                choices("Teams", routes.teams, $route.teams)
                choices("People", routes.people, $route.people)
            }
        }
        .navigationTitle(route.version == nil ? "Save route" : "Edit route")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(isDrawn ? "Back" : "Cancel") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save).disabled(!isReady)
            }
        }
    }

    private var name: String { route.name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isReady: Bool {
        !name.isEmpty && (viewers != .chosen || !route.teams.isEmpty || !route.people.isEmpty)
    }

    private func save() {
        var route = route
        route.name = name
        route.isPublic = viewers == .everyone
        if viewers != .chosen { (route.teams, route.people) = ([], []) }
        model.saveRoute(route)
        routes.draft = nil
        onSaved(route)
    }

    @ViewBuilder
    private func choices(_ title: String, _ choices: [RouteStore.Choice], _ chosen: Binding<[String]>) -> some View {
        if !choices.isEmpty {
            Section(title) {
                ForEach(choices) { choice in
                    Toggle(choice.name, isOn: Binding(
                        get: { chosen.wrappedValue.contains(choice.id) },
                        set: { isOn in
                            chosen.wrappedValue.removeAll { $0 == choice.id }
                            if isOn { chosen.wrappedValue.append(choice.id) }
                        }
                    ))
                }
            }
        }
    }
}

/// Along the bottom of the map while a route is being drawn
struct DrawPanel: View {
    @EnvironmentObject var routes: RouteStore
    let onNext: () -> Void

    @State private var isDiscarding = false

    var body: some View {
        if let draft = routes.draft {
            let points = draft.route.points
            VStack(alignment: .leading, spacing: 8) {
                Text(hint(for: draft))
                    .font(.subheadline.weight(.semibold))
                if points.count > 1 {
                    Text(RouteLine.describe(points)).font(.subheadline).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") {
                        if points.count > 1 { isDiscarding = true } else { routes.draft = nil }
                    }
                    Spacer()
                    Button(draft.picked == nil ? "Undo" : "Remove point") { routes.draft?.removePoint() }
                        .disabled(points.isEmpty)
                    Spacer()
                    Button("Next") {
                        routes.draft?.route.points = RouteHeights.add(to: points)
                        routes.draft?.picked = nil
                        routes.draft?.isDrawing = false
                        onNext()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(points.count < 2)
                }
                .frame(minHeight: 44)
            }
            .padding(14)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .confirmationDialog("Discard this route?", isPresented: $isDiscarding, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { routes.draft = nil }
            }
        }
    }

    private func hint(for draft: RouteDraft) -> String {
        if let picked = draft.picked { return "Tap where point \(picked + 1) should go" }
        if draft.route.points.isEmpty { return "Tap the map where the route starts" }
        return "Tap to add points. Tap a point to move it."
    }
}

/// On the map, for the route last tapped or opened
struct RouteDetails: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var routes: RouteStore

    let id: String
    let onShow: (Route) -> Void
    let onEdit: (Route) -> Void
    let onClose: () -> Void

    @State private var isDeleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let route = routes.route(id) {
                Text(route.name).font(.headline)
                Text(RouteLine.describe(route.points))
                Text(route.audience + date(of: route)).foregroundStyle(.secondary)
                if !route.isConfirmed {
                    if cotClient.isUrgentQueued {
                        Text("Waiting for signal").foregroundStyle(.orange)
                    } else {
                        Button("Not saved on the server yet. Try again") { model.saveRoute(route) }
                    }
                }
                Text("Check conditions and piste closures before you go.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 20) {
                    Button("Hide") {
                        routes.show(id, false)
                        onClose()
                    }
                    Button("Show whole route") { onShow(route) }
                }
                .frame(minHeight: 40)
                HStack(spacing: 20) {
                    ShareLink(
                        item: GPXFile(name: route.name, points: route.points), preview: SharePreview(route.name)
                    ) { Text("Export") }
                    if route.isOwn {
                        Button("Edit") { onEdit(route) }
                        Button("Delete", role: .destructive) { isDeleting = true }
                    }
                }
                .frame(minHeight: 40)
            } else {
                Text("This route was removed").foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .padding(.top, 12)
        .confirmationDialog("Delete this route?", isPresented: $isDeleting, titleVisibility: .visible) {
            Button("Delete for everyone", role: .destructive) {
                model.deleteRoute(id)
                onClose()
            }
        }
    }

    /// When it was last changed. The server's version is that time in milliseconds.
    private func date(of route: Route) -> String {
        guard let time = route.version.flatMap(Double.init) else { return "" }
        return " · " + Date(timeIntervalSince1970: time / 1000).formatted(date: .abbreviated, time: .omitted)
    }
}

/// A route to send to other apps: its name and line, not who made it or has it
private struct GPXFile: Transferable {
    let name: String
    let points: [RoutePoint]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .gpx) { route in
            let safe = route.name.filter { $0.isLetter || $0.isNumber || " _-".contains($0) }
                .trimmingCharacters(in: .whitespaces)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent(safe.isEmpty ? "route" : safe).appendingPathExtension("gpx")
            try Data(RouteLine.gpx(name: route.name, points: route.points).utf8).write(to: file)
            return SentTransferredFile(file)
        }
    }
}

import Combine
import Foundation

/// A ski route: this phone's own, or one it may see. The server decides who can (server/skitak/routes.py).
struct Route: Codable, Identifiable, Equatable {
    let id: String
    /// The server's. Nil until it has the route.
    var version: String?
    var name: String
    var points: [RoutePoint]
    /// Who made it
    var by = ""
    /// Who it is shared with, as far as this person may know: "Family, Ivy"
    var to = ""
    var isOwn = true
    var isPublic = false
    /// Known for own routes only
    var teams: [String] = []
    var people: [String] = []
    /// On the map
    var isShown = true
    /// The server has it as it is here
    var isConfirmed = true

    var audience: String {
        let to = [self.to, isPublic ? "everyone on SkiTAK" : ""].filter { !$0.isEmpty }.joined(separator: ", ")
        if isOwn { return to.isEmpty ? "Only you" : "Shared with \(to)" }
        return "From \(by)" + (to.isEmpty ? "" : " to \(to)")
    }
}

/// One being drawn, read from a file, or changed
struct RouteDraft: Equatable {
    var route: Route
    /// Drawn here, so its points can be moved
    var isDrawn = false
    /// On the map, as opposed to choosing its name and who sees it
    var isDrawing = false
    /// The point that the next tap moves
    var picked: Int?

    static func new(name: String = "", points: [RoutePoint] = []) -> RouteDraft {
        RouteDraft(route: Route(
            id: UUID().uuidString.lowercased(), name: name, points: points, isConfirmed: false
        ))
    }

    mutating func tap(at place: RoutePoint) {
        if let picked {
            route.points[picked] = place
            self.picked = nil
        } else if route.points.count < RouteLine.maxPoints {
            route.points.append(place)
        }
    }

    mutating func tap(point index: Int) {
        guard route.points.indices.contains(index) else { return }
        picked = picked == index ? nil : index
    }

    /// The point picked, or else the last
    mutating func removePoint() {
        if let index = picked ?? route.points.indices.last { route.points.remove(at: index) }
        picked = nil
    }
}

/// Routes, kept on the phone so that they work without signal. Each time it
/// connects, and when the server says that one changed, the phone asks for
/// those that are new to it, and forgets those it may no longer see.
final class RouteStore: ObservableObject {

    struct Choice: Codable, Identifiable, Hashable {
        let id: String
        let name: String
        /// A team's
        var colour: String?
    }

    private struct Saved: Codable {
        var routes: [Route] = []
        var teams: [Choice] = []
        var people: [Choice] = []
        /// The server has answered, so a route that comes later is news
        var isInStep = false
    }

    @Published private var saved: Saved { didSet { save() } }
    @Published var draft: RouteDraft?
    /// Why the last file couldn't be used
    @Published var fileError: String?
    /// A file was opened from another app, so the routes need to be in front
    @Published var hasOpenedFile = false

    /// Called with what to send
    var onAsk: ((String) -> Void)?
    /// Called for each route that someone newly shares with this person or their team
    var onNew: ((Route) -> Void)?

    private let file: URL

    init(directory: URL = EventQueue.defaultDirectory) {
        file = directory.appendingPathComponent("routes.json")
        saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    var teams: [Choice] { saved.teams }
    var people: [Choice] { saved.people }
    /// By name
    var routes: [Route] { saved.routes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
    var shown: [Route] { saved.routes.filter(\.isShown) }

    func route(_ id: String) -> Route? { saved.routes.first { $0.id == id } }

    // MARK: - From the server

    func receive(_ xml: String) {
        // Most events are positions
        guard xml.contains("t-x-skitak"), let event = RouteReader.read(xml) else { return }
        if event.type == CoTBuilder.syncType {
            if event.isCatchUp { ask() }  // so this phone is connected
            return
        }
        guard event.type == CoTBuilder.routesType else { return }
        if event.hasChanged { ask() }
        var new = saved
        var news: [Route] = []
        for var route in event.routes {
            let known = self.route(route.id)
            let isSharedWithMe = !route.isOwn && !route.to.isEmpty
            route.isShown = known?.isShown ?? isSharedWithMe
            new.routes = new.routes.filter { $0.id != route.id } + [route]
            if known == nil, isSharedWithMe, saved.isInStep { news.append(route) }
        }
        if let listed = event.listed {
            new.routes.removeAll { $0.isConfirmed && !listed.contains($0.id) }
            new.teams = event.teams
            new.people = event.people
            new.isInStep = true
        }
        saved = new
        news.forEach { onNew?($0) }
    }

    /// For the teams and people to choose from, and any routes that are new or changed
    func ask() {
        onAsk?(CoTBuilder.askForRoutesEvent(having: saved.routes))
    }

    // MARK: - From this phone

    /// Shows it straight away. The server's copy confirms it later. Returns what to send.
    func saveOwn(_ route: Route) -> String {
        var route = route
        let chosen = (teams.filter { route.teams.contains($0.id) } + people.filter { route.people.contains($0.id) })
        route.to = chosen.map(\.name).joined(separator: ", ")
        route.isShown = true
        route.isConfirmed = false
        saved.routes = saved.routes.filter { $0.id != route.id } + [route]
        return CoTBuilder.saveRouteEvent(route)
    }

    func remove(_ id: String) { saved.routes.removeAll { $0.id == id } }

    func show(_ id: String, _ isShown: Bool) {
        guard let index = saved.routes.firstIndex(where: { $0.id == id }) else { return }
        saved.routes[index].isShown = isShown
    }

    /// For when the phone joins another group
    func removeAll() {
        saved = Saved()
        draft = nil
        hasOpenedFile = false
    }

    // MARK: - Files

    func open(_ file: URL, fromAnotherApp: Bool = false) {
        fileError = nil
        defer { if fromAnotherApp { hasOpenedFile = true } }
        guard draft == nil else {
            fileError = "Save or cancel the route you are making first"
            return
        }
        Task { @MainActor in
            do {
                let (name, points) = try await Task.detached(priority: .userInitiated) {
                    // iOS leaves a copy when another app hands over a file
                    defer { if file.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: file) } }
                    let (name, points) = try RouteLine.read(file)
                    return (name, RouteHeights.add(to: points))
                }.value
                draft = .new(name: name, points: points)
            } catch {
                fileError = (error as? RouteLine.FileError)?.errorDescription ?? "That file couldn't be opened"
            }
        }
    }

    private func save() {
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }
}

/// The server's answers about routes, which are unlike other events
private final class RouteReader: NSObject, XMLParserDelegate {
    var type = ""
    /// The answer to `CoTBuilder.catchUpEvent`, as opposed to one that only has pictures
    var isCatchUp = true
    var hasChanged = false
    var routes: [Route] = []
    /// Every route this person may see, in the last event of an answer
    var listed: Set<String>?
    var teams: [RouteStore.Choice] = []
    var people: [RouteStore.Choice] = []
    private var isInRoute = false

    static func read(_ xml: String) -> RouteReader? {
        guard let start = xml.range(of: "<event") else { return nil }
        let reader = RouteReader()
        let parser = XMLParser(data: Data(xml[start.lowerBound...].utf8))
        parser.delegate = reader
        return parser.parse() ? reader : nil
    }

    func parser(
        _ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        switch name {
        case "event":
            type = attributes["type"] ?? ""
        case "icon":
            isCatchUp = false
        case "changed":
            hasChanged = true
        case "route":
            guard let id = attributes["id"], UUID(uuidString: id) != nil,
                  let points = RouteLine.points(in: attributes["line"] ?? "") else { return }
            isInRoute = true
            routes.append(Route(
                id: id, version: attributes["v"], name: attributes["name"] ?? "Route", points: points,
                by: attributes["by"] ?? "Someone", to: attributes["to"] ?? "",
                isOwn: attributes["own"] == "1", isPublic: attributes["public"] == "1"
            ))
        case "routes":
            listed = []
        case "has":
            if let id = attributes["id"] { listed?.insert(id) }
        case "team", "person":
            guard let id = attributes["id"] else { return }
            if isInRoute {
                if name == "team" { routes[routes.count - 1].teams.append(id) }
                else { routes[routes.count - 1].people.append(id) }
            } else if let title = attributes["name"], listed != nil {
                let choice = RouteStore.Choice(id: id, name: title, colour: attributes["color"])
                if name == "team" { teams.append(choice) } else { people.append(choice) }
            }
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?
    ) {
        if name == "route" { isInRoute = false }
    }
}

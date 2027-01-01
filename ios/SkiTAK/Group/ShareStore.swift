import CoreLocation
import Foundation

/// Team chat and shared points. The server keeps both for a week and sends
/// what this phone missed each time it connects, so an item can arrive twice.
/// Saved on the phone too, so they can be read without signal.
final class ShareStore: ObservableObject {

    struct Team: Codable, Identifiable, Hashable {
        /// The server's group. Empty means everyone, for admins.
        let id: String
        let name: String
    }

    /// A picture for a point, from a set that every TAK app has
    struct Icon: Codable, Hashable {
        let path: String
        let name: String
    }

    /// Who to send to: a team or other choice from the server, or one person by their phone's ID
    enum Recipient: Hashable {
        case team(Team)
        case person(uid: String, name: String)

        var name: String {
            switch self {
            case .team(let team): return team.name
            case .person(_, let name): return name
            }
        }
    }

    struct Item: Codable, Identifiable, Equatable {
        enum Kind: Codable { case message, point }

        let id: String
        let kind: Kind
        /// The message, or the point's name
        let text: String
        let sender: String
        let senderUID: String
        /// Nil if the sender's app can't choose a team
        let teamID: String?
        /// Sent to one person, or to instructors, so answers go to the sender
        let isDirect: Bool
        let time: Date
        let latitude: Double
        let longitude: Double
        /// A picture's path, or nil for a spot in this colour
        let icon: String?
        let argb: Int?
        let isOwn: Bool
        /// The server has it. False only for this phone's own.
        var isConfirmed: Bool
        var isRead: Bool
        /// What was sent, to try again with
        let xml: String?
        /// For this phone's own: who it was sent to
        var recipient: String?

        var coordinate: CLLocationCoordinate2D {
            CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    private struct Saved: Codable {
        var teams: [Team] = []
        var items: [Item] = []
        // Optional, or what an older version of the app saved couldn't be read
        var iconChoices: [Icon]?
        var pictures: [String: Data]?
    }

    static let maxMessageLength = 250
    static let maxNameLength = 64
    private static let keepFor: TimeInterval = 7 * 24 * 60 * 60

    @Published private var saved: Saved { didSet { save() } }
    /// While true, new messages count as read and don't notify
    var isShowingChat = false { didSet { if isShowingChat { markRead() } } }

    /// Called for each new item from someone else, unless it is old
    var onNew: ((Item) -> Void)?

    /// Called with the paths of pictures to ask the server for
    var onMissingPictures: (([String]) -> Void)?
    private var askedFor: Set<String> = []

    private let ownUID: String
    private let file: URL

    init(ownUID: String = CoTBuilder.deviceUID, directory: URL = EventQueue.defaultDirectory) {
        self.ownUID = ownUID
        file = directory.appendingPathComponent("shared.json")
        saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
        saved.items.removeAll { $0.time < Date().addingTimeInterval(-Self.keepFor) }
    }

    var teams: [Team] { saved.teams }
    var iconChoices: [Icon] { saved.iconChoices ?? [] }
    var messages: [Item] { saved.items.filter { $0.kind == .message }.sorted { $0.time < $1.time } }
    var points: [Item] { saved.items.filter { $0.kind == .point } }
    var unreadCount: Int { saved.items.filter { $0.kind == .message && !$0.isRead }.count }

    func picture(_ path: String?) -> Data? { path.flatMap { saved.pictures?[$0] } }

    func item(_ id: String) -> Item? { saved.items.first { $0.id == id } }

    /// "Maya to Family", as far as is known
    func destination(of item: Item) -> String? {
        if item.isOwn, let recipient = item.recipient { return recipient }
        return teams.first { $0.id == item.teamID }?.name ?? (item.isDirect && !item.isOwn ? "you" : nil)
    }

    // MARK: - From the server

    func receive(_ xml: String) {
        guard let event = CoTEvent.parse(xml) else { return }
        if event.type == CoTBuilder.syncType {
            if event.pictures.isEmpty { caughtUp(event) }
            else { saved.pictures = (saved.pictures ?? [:]).merging(event.pictures) { $1 } }
        } else if event.type == "t-x-d-d" {
            if saved.items.contains(where: { event.linkedUIDs.contains($0.id) }) {
                saved.items.removeAll { event.linkedUIDs.contains($0.id) }
            }
        } else {
            add(event, isConfirmed: true)
        }
        // The server sends 50 at a time. Its answer comes back here, and asks for more.
        let missing = Set(iconChoices.map(\.path) + points.compactMap(\.icon))
            .subtracting((saved.pictures ?? [:]).keys).subtracting(askedFor).prefix(50)
        if !missing.isEmpty {
            askedFor.formUnion(missing)
            onMissingPictures?(Array(missing))
        }
    }

    /// The server's list of teams, and of the points that still exist
    private func caughtUp(_ event: CoTEvent) {
        var new = saved
        new.teams = event.teams
        new.iconChoices = event.iconChoices
        askedFor = []  // this may be a new connection
        new.items.removeAll { $0.kind == .point && $0.isConfirmed && !event.itemUIDs.contains($0.id) }
        saved = new
    }

    private func add(_ event: CoTEvent, isConfirmed: Bool, xml: String? = nil, recipient: String? = nil) {
        let kind: Item.Kind
        let text: String
        if event.isChat, let remarks = event.remarks, !remarks.isEmpty {
            (kind, text) = (.message, remarks)
        } else if event.isPlace, event.coordinate != nil {
            (kind, text) = (.point, event.callsign ?? "Point")
        } else {
            return
        }
        let known = item(event.uid)
        // Only a point can change after it was sent
        if let known, known.kind == .message || known.kind != kind {
            confirm(known.id)
            return
        }
        let isOwn = event.creatorUID == ownUID
        let item = Item(
            id: event.uid, kind: kind, text: text,
            sender: event.creator ?? "Someone", senderUID: event.creatorUID,
            teamID: event.destinationGroup, isDirect: event.isDirect, time: event.time,
            latitude: event.coordinate?.latitude ?? 0, longitude: event.coordinate?.longitude ?? 0,
            icon: kind == .point ? event.icon : nil, argb: event.argb,
            isOwn: isOwn, isConfirmed: isConfirmed, isRead: isOwn || isShowingChat,
            xml: xml ?? known?.xml, recipient: recipient ?? known?.recipient
        )
        saved.items = saved.items.filter { $0.id != item.id } + [item]
        if known == nil, !isOwn, item.time > Date().addingTimeInterval(-60 * 60) { onNew?(item) }
    }

    private func confirm(_ id: String) {
        guard let index = saved.items.firstIndex(where: { $0.id == id }), !saved.items[index].isConfirmed
        else { return }
        saved.items[index].isConfirmed = true
    }

    // MARK: - From this phone

    /// Shows something straight away; the server's copy confirms it later
    func addOwn(_ xml: String, to recipient: Recipient) {
        guard let event = CoTEvent.parse(xml) else { return }
        add(event, isConfirmed: false, xml: xml, recipient: recipient.name)
    }

    func remove(_ id: String) {
        saved.items.removeAll { $0.id == id }
    }

    /// For when the phone joins another group
    func removeAll() {
        saved = Saved()
    }

    private func markRead() {
        guard unreadCount > 0 else { return }
        var new = saved
        for index in new.items.indices { new.items[index].isRead = true }
        saved = new
    }

    private func save() {
        try? JSONEncoder().encode(saved).write(to: file, options: .atomic)
    }
}

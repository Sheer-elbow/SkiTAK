import SwiftUI

/// Messages to and from your teams, and people who wrote to you directly
struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var group: GroupStore
    @EnvironmentObject var shared: ShareStore

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var text = ""
    @State private var chosen: ShareStore.Recipient?

    var body: some View {
        messages
            .safeAreaInset(edge: .top) { header }
            .safeAreaInset(edge: .bottom) { composer }
            .onAppear { cotClient.catchUp() }  // in case the teams have changed
            // Left open in a pocket, it must still notify
            .onChange(of: scenePhase, initial: true) { shared.isShowingChat = scenePhase == .active }
            .onDisappear { shared.isShowingChat = false }
    }

    private var recipient: ShareStore.Recipient? {
        if case .team(let team)? = chosen, !shared.teams.contains(team) { return firstTeam }
        return chosen ?? firstTeam
    }

    private var firstTeam: ShareStore.Recipient? { shared.teams.first.map { .team($0) } }

    /// SOS is in the same corner as on the map, so the way back is on the other side
    private var header: some View {
        ZStack {
            Text("Chat").font(.headline).accessibilityAddTraits(.isHeader)
            HStack {
                Button { dismiss() } label: {
                    Label("Map", systemImage: "chevron.left").frame(minWidth: 60, minHeight: 60, alignment: .leading)
                }
                Spacer()
                SOSButton(size: 60)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Messages

    private var messages: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if shared.messages.isEmpty {
                    Text("No messages in the last 7 days")
                        .foregroundStyle(.secondary)
                        .padding(.top, 60)
                }
                ForEach(shared.messages) { message in
                    MessageRow(message: message) { chosen = reply(to: message) }
                }
            }
            .padding()
        }
        .defaultScrollAnchor(.bottom)
    }

    private func reply(to message: ShareStore.Item) -> ShareStore.Recipient? {
        if message.isDirect { return .person(uid: message.senderUID, name: message.sender) }
        return shared.teams.first { $0.id == message.teamID }.map { .team($0) } ?? chosen
    }

    // MARK: - Writing

    private var composer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.isSharing {
                Text("You're paused. Your message will go, but new ones only arrive while you share your location.")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            if let recipient {
                recipientMenu(recipient)
                HStack(alignment: .bottom) {
                    TextField("Message", text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .padding(10)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityIdentifier("message")
                        .onChange(of: text) { _, new in
                            if new.count > ShareStore.maxMessageLength {
                                text = String(new.prefix(ShareStore.maxMessageLength))
                            }
                        }
                    Button {
                        model.sendMessage(text, to: recipient)
                        text = ""
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 32))
                            .frame(width: 44, height: 44)
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send")
                }
            } else {
                Text("You can write once this phone has connected and the server has sent your teams.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private func recipientMenu(_ recipient: ShareStore.Recipient) -> some View {
        Menu {
            Section("Teams") {
                ForEach(shared.teams) { team in
                    Button(team.name) { chosen = .team(team) }
                }
            }
            Section("One person") {
                ForEach(group.people.values.sorted { $0.callsign < $1.callsign }) { person in
                    Button(person.callsign) { chosen = .person(uid: person.id, name: person.callsign) }
                }
            }
        } label: {
            Label("To: \(recipient.name)", systemImage: "chevron.up.chevron.down")
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 32)
        }
        .accessibilityIdentifier("recipient")
    }
}

private struct MessageRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var shared: ShareStore

    let message: ShareStore.Item
    let onReply: () -> Void

    var body: some View {
        VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 4) {
            Text(heading).font(.caption).foregroundStyle(.secondary)
            Text(message.text)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .foregroundStyle(message.isOwn ? .white : .primary)
                .background(
                    message.isOwn ? AnyShapeStyle(.blue) : AnyShapeStyle(.quaternary),
                    in: RoundedRectangle(cornerRadius: 14)
                )
            if !message.isConfirmed {
                if cotClient.isUrgentQueued {
                    Text("Waiting for signal").font(.caption).foregroundStyle(.orange)
                } else {
                    Button("Not confirmed. Try again") { model.sendAgain(message) }.font(.caption)
                }
            } else if message.isDirect && !message.isOwn {
                Button("Reply", action: onReply).font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.isOwn ? .trailing : .leading)
    }

    private var heading: String {
        let name = message.isOwn ? "You" : message.sender
        let destination = shared.destination(of: message).map { " to \($0)" } ?? ""
        let isToday = Calendar.current.isDateInToday(message.time)
        let time = message.time.formatted(date: isToday ? .omitted : .abbreviated, time: .shortened)
        return "\(name)\(destination) · \(time)"
    }
}

/// Opens the form for sharing the tapped point
struct SharePointButton: View {
    @EnvironmentObject var shared: ShareStore

    let latitude: Double
    let longitude: Double
    let onShared: () -> Void

    @State private var isNaming = false

    var body: some View {
        Button("Share this point") { isNaming = true }
            .font(.subheadline.weight(.semibold))
            .disabled(shared.teams.isEmpty)
            .sheet(isPresented: $isNaming) {
                SharePointForm(latitude: latitude, longitude: longitude, onShared: onShared)
                    .presentationDetents([.medium, .large])
            }
    }
}

private struct SharePointForm: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var shared: ShareStore
    @Environment(\.dismiss) private var dismiss

    let latitude: Double
    let longitude: Double
    let onShared: () -> Void

    @State private var name = ""
    @State private var icon: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name, such as Lunch", text: $name)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 48))]) {
                    choice(nil, "Spot")
                    ForEach(shared.iconChoices, id: \.self) { choice($0.path, $0.name) }
                }
                Section {
                    ForEach(shared.teams) { team in
                        Button("Share with \(team.name)") {
                            model.sharePoint(name, latitude: latitude, longitude: longitude, icon: icon, with: team)
                            dismiss()
                            onShared()
                        }
                    }
                } footer: {
                    Text("It stays on their maps for 7 days, or until you remove it.")
                }
            }
            .navigationTitle("Share this point")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func choice(_ path: String?, _ name: String) -> some View {
        Button { icon = path } label: {
            Group {
                if let image = shared.picture(path).flatMap(UIImage.init(data:)) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: path == nil ? "circle.inset.filled" : "questionmark")
                        .foregroundStyle(.yellow)
                }
            }
            .frame(width: 28, height: 28)
            .padding(8)
            .background(icon == path ? Color.blue.opacity(0.3) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .accessibilityAddTraits(icon == path ? .isSelected : [])
    }
}

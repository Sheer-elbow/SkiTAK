import CoreLocation
import SwiftUI

/// Is my position getting through, and how good is it?
struct StatusView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var locationManager: LocationManager
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var deepLinkHandler: DeepLinkHandler

    /// The dashboard web page has its own SOS button
    let onSOS: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isShowingDashboard = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    row("Name", cotClient.configuration?.callsign ?? "")
                    row("Group", cotClient.configuration?.teamName ?? "")
                    row("Server", cotClient.configuration?.host ?? "")
                }

                Section {
                    Toggle("Share my location", isOn: Binding(
                        get: { model.isSharing },
                        set: { model.setSharing($0) }
                    ))
                    HStack {
                        Text("Connection")
                        Spacer()
                        Circle().fill(cotClient.connectionState.colour).frame(width: 10, height: 10)
                        Text(cotClient.connectionState.label(isSharing: model.isSharing)).foregroundStyle(.secondary)
                    }
                    if case .failed(let reason) = cotClient.connectionState, model.isSharing {
                        Text(reason).font(.footnote).foregroundStyle(.orange)
                    }
                    if cotClient.queuedEventCount > 0 {
                        row("Waiting to send", "\(cotClient.queuedEventCount)")
                    }
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        row("GPS", model.isSharing ? locationManager.accuracyLabel : "Paused")
                    }
                    if let warning = locationManager.warning {
                        Button(warning) { LocationManager.openSettings() }.font(.footnote)
                    }
                }

                if let error = deepLinkHandler.enrollmentError {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }

                Section {
                    Button("Open guide dashboard") { isShowingDashboard = true }
                } footer: {
                    Text("Needs a guide's username and password, and a signal.")
                }
            }
            .navigationTitle("Status")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .sheet(isPresented: $isShowingDashboard) {
            DashboardSheet(host: cotClient.configuration?.host ?? "") {
                isShowingDashboard = false
                dismiss()
                onSOS()
            }
        }
    }

    // MARK: - Labels

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value)
    }
}

/// The web dashboard, for guides.
private struct DashboardSheet: View {
    let host: String
    let onSOS: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var isLoading = false

    var body: some View {
        NavigationStack {
            WebViewContainer(serverAddress: host, isLoading: $isLoading) { message in
                switch message.handler {
                case .sos:      onSOS()
                case .pttStart: PTTManager.shared.startTransmitting()
                case .pttStop:  PTTManager.shared.stopTransmitting()
                case .shareTrack, .requestLocation: break
                }
            }
            .overlay { if isLoading { ProgressView() } }
            .navigationTitle("Dashboard")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

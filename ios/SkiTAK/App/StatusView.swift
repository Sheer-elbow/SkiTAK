import CoreLocation
import SwiftUI

/// The main screen until the built-in map arrives: is my position getting
/// through, how good is it, and SOS.
struct StatusView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var locationManager: LocationManager
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var deepLinkHandler: DeepLinkHandler

    @State private var isConfirmingSOS = false
    @State private var isShowingDashboard = false

    var body: some View {
        VStack(spacing: 16) {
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
                        Circle().fill(connectionColor).frame(width: 10, height: 10)
                        Text(connectionLabel).foregroundStyle(.secondary)
                    }
                    if case .failed(let reason) = cotClient.connectionState, model.isSharing {
                        Text(reason).font(.footnote).foregroundStyle(.orange)
                    }
                    if cotClient.queuedEventCount > 0 {
                        row("Waiting to send", "\(cotClient.queuedEventCount)")
                    }
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        row("GPS", gpsLabel)
                    }
                    if let warning = locationWarning {
                        Button(warning) { openSettings() }.font(.footnote)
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
            .scrollContentBackground(.hidden)

            sosPanel
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
        }
        .confirmationDialog("Send an SOS to your group?", isPresented: $isConfirmingSOS, titleVisibility: .visible) {
            Button("Send SOS", role: .destructive) { model.triggerSOS() }
        } message: {
            Text("This alerts your guide's dashboard and group. It does not contact mountain rescue: call 112 for that.")
        }
        .sheet(isPresented: $isShowingDashboard) {
            DashboardSheet(host: cotClient.configuration?.host ?? "") {
                isShowingDashboard = false
                isConfirmingSOS = true
            }
        }
    }

    // MARK: - SOS

    @ViewBuilder
    private var sosPanel: some View {
        if model.sos == .idle {
            Button { isConfirmingSOS = true } label: {
                Text("SOS")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, minHeight: 56)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        } else {
            VStack(spacing: 10) {
                Text(sosLabel).font(.headline).multilineTextAlignment(.center)
                Text("Call 112 for mountain rescue.").font(.subheadline)
                Button("Cancel SOS") { model.cancelSOS() }
            }
            .frame(maxWidth: .infinity)
            .padding()
            .background(Color.red.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var sosLabel: String {
        switch model.sos {
        case .idle:             return ""
        case .waitingForFix:    return "SOS not sent yet: waiting for a GPS position"
        case .waitingForSignal: return "SOS not sent yet: waiting for a connection"
        case .sent(let date):   return "SOS sent at \(date.formatted(date: .omitted, time: .shortened))"
        }
    }

    // MARK: - Labels

    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value)
    }

    private var connectionColor: Color {
        switch cotClient.connectionState {
        case .connected:    return .green
        case .connecting:   return .yellow
        case .disconnected: return .gray
        case .failed:       return .orange
        }
    }

    private var connectionLabel: String {
        switch cotClient.connectionState {
        case .connected:    return "Live"
        case .connecting:   return "Connecting…"
        case .disconnected: return model.isSharing ? "Offline" : "Paused"
        case .failed:       return "Retrying"
        }
    }

    private var gpsLabel: String {
        guard model.isSharing else { return "Paused" }
        guard let fix = locationManager.location else { return "Waiting for a position" }
        let accuracy = Measurement(value: fix.horizontalAccuracy, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(0))))
        let age = Int(Date().timeIntervalSince(fix.timestamp))
        return age < 15 ? "Within \(accuracy)" : "Within \(accuracy), \(age) s ago"
    }

    private var locationWarning: String? {
        switch locationManager.authorizationStatus {
        case .denied, .restricted:
            return "Location is off for SkiTAK. Tap to open Settings."
        case .authorizedAlways, .authorizedWhenInUse:
            return locationManager.isPrecise
                ? nil
                : "Precise Location is off, so your position may be miles out. Tap to open Settings."
        default:
            return nil
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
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

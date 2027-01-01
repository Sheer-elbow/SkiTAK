import CoreLocation
import SwiftUI

/// What to do in an emergency: who to call, where you are, and telling your group.
/// The position comes from the phone's GPS, so it needs no signal.
struct GetHelpView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var locationManager: LocationManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Link(destination: URL(string: "tel:112")!) {
                        Text("Call 112").font(.title2.bold()).frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)

                    position
                    tellGroup

                    if let fix = locationManager.location {
                        ShareLink(item: fix.shareText) {
                            Text("Share my position").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
                        }
                        .buttonStyle(.bordered)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Also give the piste name and the number on the nearest marker pole.")
                        Text("**No signal?** Call 112 anyway. An iPhone 14 or later can offer to reach the emergency services by satellite.")
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding()
            }
            .navigationTitle("Get help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                // On the left, so that a second tap on it can't land on SOS
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
        }
        .onAppear { model.keepPositionFresh(true) }
        .onDisappear { model.keepPositionFresh(false) }
    }

    private var position: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let fix = locationManager.location {
                Text("Read this out: I am at").font(.subheadline).foregroundStyle(.secondary)
                Text(fix.spokenPosition)
                    .font(.title.bold().monospacedDigit())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("my-position")
                if let height = fix.heightText {
                    LabeledContent("Height", value: height)
                }
                // Redrawn so that an old position says so
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    LabeledContent("Accuracy", value: locationManager.accuracyLabel)
                }
            } else {
                Text("Waiting for a position").font(.headline)
            }
            if let warning = locationManager.warning {
                Button(warning) { LocationManager.openSettings() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var tellGroup: some View {
        if model.sos == .idle {
            Button { model.triggerSOS() } label: {
                Text("Send SOS to my group").font(.headline).frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            Text("This alerts your group and guide, not mountain rescue.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            SOSPanel()
        }
    }
}

extension CLLocation {
    /// "45.46830 north" and "6.90560 east", to read out over the phone
    var spokenPosition: String {
        let (latitude, longitude) = (coordinate.latitude, coordinate.longitude)
        return String(format: "%.5f", abs(latitude)) + (latitude < 0 ? " south\n" : " north\n")
            + String(format: "%.5f", abs(longitude)) + (longitude < 0 ? " west" : " east")
    }

    /// Nil when GPS hasn't worked out a height
    var heightText: String? {
        verticalAccuracy > 0 ? "\(Int(altitude.rounded()).formatted()) m" : nil
    }

    /// For someone who isn't on SkiTAK. The link opens on any phone.
    var shareText: String {
        let point = String(format: "%.5f,%.5f", coordinate.latitude, coordinate.longitude)
        let time = timestamp.formatted(date: .omitted, time: .shortened)
        return "I was at \(point) at \(time), within \(Distance.text(horizontalAccuracy)). "
            + "https://www.google.com/maps/search/?api=1&query=\(point)"
    }
}

import SwiftUI

/// Shown until the phone has joined a group.
struct OnboardingView: View {
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var deepLinkHandler: DeepLinkHandler

    @State private var pastedLink = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 32) {
                VStack(spacing: 8) {
                    Image(systemName: "map.fill")
                        .font(.system(size: 56))
                        .foregroundStyle(.blue)
                    Text("SkiTAK")
                        .font(.largeTitle.bold())
                    Text("Outdoor group awareness")
                        .font(.subheadline)
                        .foregroundStyle(.gray)
                }
                .padding(.top, 60)

                VStack(alignment: .leading, spacing: 20) {
                    InstructionRow(
                        icon: "link",
                        title: "Join a group",
                        detail: "Ask your guide for an invite link, then tap it or paste it below."
                    )
                    InstructionRow(
                        icon: "location.fill",
                        title: "Allow location access",
                        detail: "Keep Precise Location on. SkiTAK keeps sharing while your screen is locked."
                    )
                    InstructionRow(
                        icon: "antenna.radiowaves.left.and.right",
                        title: "You're live",
                        detail: "Your guide and group can see where you are. You can pause sharing at any time."
                    )
                }

                VStack(spacing: 12) {
                    TextField("https://your-server/join/…", text: $pastedLink)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(join)
                    Button("Join", action: join)
                        .buttonStyle(.borderedProminent)
                        .disabled(pastedLink.isEmpty)

                    if let error = deepLinkHandler.enrollmentError {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }
                }
            }
            .padding(.horizontal, 28)
        }
        .foregroundStyle(.white)
    }

    private func join() {
        deepLinkHandler.handle(
            pastedText: pastedLink, knownServer: cotClient.configuration?.host
        )
    }
}

private struct InstructionRow: View {
    let icon: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(.blue)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.gray)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

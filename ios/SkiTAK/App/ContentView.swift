import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var cotClient: CoTClient
    @EnvironmentObject var deepLinkHandler: DeepLinkHandler

    var body: some View {
        ZStack {
            Color(red: 0.06, green: 0.07, blue: 0.09).ignoresSafeArea()

            // cotClient is observed here so that joining switches the screen
            if cotClient.configuration != nil && model.isEnrolled {
                StatusView()
            } else {
                OnboardingView()
            }

            if deepLinkHandler.isEnrolling {
                enrollingOverlay
            }
        }
        .alert(
            "Join this group?",
            isPresented: Binding(
                get: { deepLinkHandler.pendingInvite != nil },
                set: { if !$0 { deepLinkHandler.pendingInvite = nil } }
            ),
            presenting: deepLinkHandler.pendingInvite
        ) { invite in
            Button("Join") { join(invite) }
            Button("Cancel", role: .cancel) {}
        } message: { invite in
            Text("Your location will be shared with the group on \(invite.hostAndPort). Only join if you know who sent the invite.")
        }
    }

    private var enrollingOverlay: some View {
        ZStack {
            Color.black.opacity(0.8).ignoresSafeArea()
            ProgressView("Joining…")
                .tint(.white)
                .foregroundStyle(.white)
        }
    }

    private func join(_ invite: InviteLink) {
        Task { @MainActor in
            guard await deepLinkHandler.accept(invite, cotClient: cotClient) else { return }
            NotificationManager.requestPermission()
            model.setSharing(true)
        }
    }
}

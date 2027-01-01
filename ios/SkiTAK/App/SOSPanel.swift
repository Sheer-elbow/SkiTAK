import SwiftUI

/// Asks before it sends, so touching it by accident does nothing
struct SOSButton: View {
    @EnvironmentObject var model: AppModel
    @State private var isConfirming = false

    var body: some View {
        Button { isConfirming = true } label: {
            // Big enough for a gloved finger
            Text("SOS")
                .font(.system(size: 24, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: 76, height: 76)
                .background(.red, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 4))
                .contentShape(Circle())
                .shadow(radius: 4)
        }
        .confirmationDialog(
            "Send an SOS to your group?", isPresented: $isConfirming, titleVisibility: .visible
        ) {
            Button("Send SOS", role: .destructive) { model.triggerSOS() }
        } message: {
            Text("This alerts your guide's dashboard and group. It does not contact mountain rescue: call 112 for that.")
        }
    }
}

/// What has happened to the SOS that was sent
struct SOSPanel: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.sos != .idle {
            VStack(spacing: 10) {
                Text(label).font(.headline).multilineTextAlignment(.center)
                Text("Call 112 for mountain rescue.").font(.subheadline)
                Button("Cancel SOS") { model.cancelSOS() }
                    .buttonStyle(.bordered)
                    .tint(.white)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding()
            .background(Color(red: 0.55, green: 0.08, blue: 0.08), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var label: String {
        switch model.sos {
        case .idle:             return ""
        case .waitingForFix:    return "SOS not sent yet: waiting for a GPS position"
        case .waitingForSignal: return "SOS not sent yet: waiting for a connection"
        case .sent(let date):   return "SOS sent at \(date.formatted(date: .omitted, time: .shortened))"
        }
    }
}

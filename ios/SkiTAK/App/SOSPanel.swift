import SwiftUI

/// The SOS button, or what has happened to the SOS that was sent
struct SOSPanel: View {
    @EnvironmentObject var model: AppModel
    @State private var isConfirming = false

    var body: some View {
        content.confirmationDialog(
            "Send an SOS to your group?", isPresented: $isConfirming, titleVisibility: .visible
        ) {
            Button("Send SOS", role: .destructive) { model.triggerSOS() }
        } message: {
            Text("This alerts your guide's dashboard and group. It does not contact mountain rescue: call 112 for that.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.sos == .idle {
            Button { isConfirming = true } label: {
                Text("SOS")
                    .font(.title2.bold())
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
        } else {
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

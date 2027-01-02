import SwiftUI

/// Opens "Get help", which is where an SOS is sent from, so touching it by
/// accident does nothing
struct SOSButton: View {
    var size: CGFloat = 76
    @State private var isGettingHelp = false

    var body: some View {
        Button { isGettingHelp = true } label: {
            // Big enough for a gloved finger
            Text("SOS")
                .font(.system(size: size * 0.32, weight: .heavy))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(.red, in: Circle())
                .overlay(Circle().strokeBorder(.white, lineWidth: 4))
                .contentShape(Circle())
                .shadow(radius: 4)
        }
        .sheet(isPresented: $isGettingHelp) { GetHelpView() }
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
        case .waitingForSignal: return "SOS not sent yet: still trying to reach the server"
        case .sent(let date):   return "SOS sent at \(date.formatted(date: .omitted, time: .shortened))"
        }
    }
}

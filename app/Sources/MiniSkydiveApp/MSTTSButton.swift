import SwiftUI

/// Capsule preview button with icon, press feedback and a live speaking state.
struct MSTTSButton: View {
    let speaking: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: speaking ? "stop.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(speaking ? "停止播报" : "试听")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundStyle(speaking ? MSDesign.rose : MSDesign.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill((speaking ? MSDesign.rose : MSDesign.primary).opacity(speaking ? 0.16 : 0.10))
            )
            .overlay(
                Capsule(style: .continuous)
                    .stroke((speaking ? MSDesign.rose : MSDesign.primary).opacity(0.30), lineWidth: 1)
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(MSTTSButtonStyle())
        .help(speaking ? "停止当前语音播报" : "试听当前播报引擎与音色")
    }
}

private struct MSTTSButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1.0)
            .opacity(configuration.isPressed ? 0.72 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

import SwiftUI

/// TextFieldLink only reports submission. Mark the handoff before triggering the system link, including VoiceOver.
struct WatchInputLinkStyle: PrimitiveButtonStyle {
    let presenting: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        Button {
            presenting()
            configuration.trigger()
        } label: { configuration.label }
        .buttonStyle(.plain)
    }
}

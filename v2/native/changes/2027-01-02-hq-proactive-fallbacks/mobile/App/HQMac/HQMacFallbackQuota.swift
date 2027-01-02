import SwiftUI

struct HQMacFallbackQuota: View {
    @Binding var proactive: Bool
    let empty: Bool

    static var explanation: String {
        hqText("HQ skips models that report no requests or tokens left until their stated reset time. Your next message may go straight to a fallback account.")
    }

    var body: some View {
        Section {
            Toggle(hqText("Skip rate-limited models"), isOn: $proactive)
                .disabled(empty)
                .accessibilityIdentifier("hq-fallbacks.proactive")
        } footer: { HQSectionFooter { Text(Self.explanation) } }
    }
}

import SwiftUI

struct HQWorkflowSourceFields: View {
    @Binding var draft: HQWorkflows.Draft

    var body: some View {
        if draft.mail {
            Section {
                TextField(hqText("Sender email address"), text: $draft.sender)
                    .keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
            } footer: {
                Text(hqText("Connect Gmail for the owner Bot in Connect Apps. When you save, approve inbox checks on the Mac."))
                Text(hqText("HQ saves matching new subjects in run history. Only the owner Bot can use them, after approval. Sender addresses can be forged."))
            }
        }
        if draft.repository, let github = Binding($draft.github) {
            Section {
                TextField(hqText("Repository (owner/name)"), text: github.name)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField(hqText("Numeric repository ID"), text: github.id).keyboardType(.numberPad)
                Picker(hqText("GitHub event"), selection: github.event) {
                    Text(hqText("Branch push")).tag("push")
                    Text(hqText("Issue opened")).tag("issues")
                }
            } footer: {
                Text(hqText("Use the same secret in GitHub. Forward signed JSON to the local URL shown after saving. HQ cannot receive public requests directly."))
            }
        }
        if draft.mail || draft.repository {
            Text(hqText("These steps use a local or API model without tools or chat history. Results stay in HQ."))
        }
    }
}

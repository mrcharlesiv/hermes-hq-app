import SwiftUI
import UIKit

private typealias Flow = HQWorkflows

private struct WorkflowDestination: View {
    let route: Flow.Route

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            let service = route.platform == "whatsapp" ? "WhatsApp" : route.platform.capitalized
            Text(verbatim: service + " · " + route.channel).font(Font.hq(.headline))
            if let thread = route.thread {
                Text(verbatim: hqText("Thread") + " · " + thread)
            } else if let message = route.eventId {
                Text(verbatim: hqText("Message") + " · " + message)
            }
            Text(verbatim: hqText("Sender") + " · " + route.sender)
        }
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
    }
}

private struct CopyWorkflowReply: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button(hqText(copied ? "Copied" : "Copy draft")) {
            UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
            copied = true
        }
        .disabled(text.isEmpty)
        .onChange(of: text) { _, _ in copied = false }
    }
}

private struct ApproveWorkflowReply: View {
    let send: () -> Void
    @State private var ready = false

    var body: some View {
        Button(hqText("Approve and send"), action: send)
            .font(Font.hq(.headline))
            .disabled(!ready)
            .task {
                // A second tap on Review or the preceding decision must never send.
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
                ready = true
            }
    }
}

struct HQWorkflowReplyCard: View {
    let detail: HQWorkflows.Detail
    let writable: Bool
    let edit: (HQWorkflows.ReplyReview) -> Void
    let submit: ([String: JSONValue]) -> Void

    var body: some View {
        if let run = detail.run, let route = run.route, let reply = detail.reply {
            Section(hqText(reply.edited ? "Edited reply" : "Reply draft")) {
                WorkflowDestination(route: route)
                Text(verbatim: reply.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if reply.fixed && ["approval", "failed"].contains(run.status) {
                    Text(hqText(Flow.Reply.warning))
                } else if run.status == "approval" {
                    Text(hqText("Send the last result to the original conversation?"))
                }
                CopyWorkflowReply(text: reply.text)
                if writable, !detail.item.locked, let review = Flow.ReplyReview(detail) {
                    if !reply.fixed {
                        Button(hqText("Edit draft")) { edit(review) }
                    }
                    Button(hqText("Decline")) { submit(Flow.request("decline", item: detail.item, run: run)) }
                    ApproveWorkflowReply {
                        if let params = review.approval(reply.text, current: detail) { submit(params) }
                    }
                    .id("\(run.id)-\(run.version)-\(detail.item.revision)")
                }
            }
        }
    }
}

struct HQWorkflowReplyEditor: View {
    let review: HQWorkflows.ReplyReview
    let current: HQWorkflows.Detail?
    let busy: Bool
    let error: String
    let submit: ([String: JSONValue]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text: String
    @State private var preview: String?
    @State private var discard = false
    @FocusState private var focused: Bool

    init(review: HQWorkflows.ReplyReview, current: HQWorkflows.Detail?, busy: Bool, error: String,
         submit: @escaping ([String: JSONValue]) -> Void) {
        self.review = review
        self.current = current
        self.busy = busy
        self.error = error
        self.submit = submit
        _text = State(initialValue: review.reply.text)
    }

    private var changed: Bool { !text.utf8.elementsEqual(review.reply.text.utf8) }
    private var stale: Bool { !error.isEmpty || !review.matches(current) }

    var body: some View {
        NavigationStack {
            Form {
                if stale {
                    Text(error.isEmpty ? hqText("This review is out of date. Copy your draft and reopen the run.") : error)
                        .foregroundStyle(Color.hqRed)
                }
                Section(hqText("Original conversation")) { WorkflowDestination(route: review.route) }
                if let preview {
                    Section(hqText("Edited reply")) {
                        Text(verbatim: preview).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        CopyWorkflowReply(text: preview)
                        Button(hqText("Edit draft")) {
                            text = preview
                            self.preview = nil
                        }
                        ApproveWorkflowReply {
                            if let params = review.approval(preview, current: current) { submit(params) }
                        }.disabled(stale)
                    }
                } else {
                    Section(hqText("Reply draft")) {
                        TextField(hqText("Reply draft"), text: $text, axis: .vertical)
                            .lineLimit(5...12)
                            .focused($focused)
                            .task { focused = true }
                        if !Flow.Reply.valid(text) {
                            Text(hqText("Enter a reply of up to 16,000 characters.")).foregroundStyle(Color.hqRed)
                        }
                        HStack {
                            CopyWorkflowReply(text: text)
                            Spacer()
                            Text(verbatim: "\(text.utf16.count.formatted()) / \(Flow.Reply.limit.formatted())")
                                .font(Font.hq(.footnote)).monospacedDigit().foregroundStyle(Color.hqLabel2)
                        }
                    }
                }
                Section {
                    DisclosureGroup(hqText("Original draft")) {
                        Text(verbatim: review.reply.text).textSelection(.enabled)
                    }
                    DisclosureGroup(hqText("Untrusted input")) {
                        Text(verbatim: review.run.input).textSelection(.enabled)
                    }
                }
            }
            .id(preview != nil)
            .hqGroupedPage()
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(hqText(preview == nil ? "Edit draft" : "Review draft"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(hqText("Cancel")) {
                        if changed { discard = true } else { dismiss() }
                    }
                }
                if preview == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(hqText("Review draft")) {
                            focused = false
                            preview = text
                        }.disabled(!changed || !Flow.Reply.valid(text) || stale)
                    }
                }
            }
            .disabled(busy)
            .confirmationDialog(hqText("Discard changes?"), isPresented: $discard, titleVisibility: .visible) {
                Button(hqText("Discard changes"), role: .destructive) { dismiss() }
            }
        }
        .interactiveDismissDisabled(changed || busy)
    }
}

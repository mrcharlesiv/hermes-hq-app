import Foundation

extension LiveChatSession {
    /// Typed /steer uses the correction bubble's existing seal/unseal path, but never session.redirect:
    /// redirect's queued response means a new turn; steer's queued response joins the running reply.
    func slashAuthoritySteer(_ text: String, shown: String?) async {
        guard !text.isEmpty else {
            appendSlashRow(command: shown, output: "Use /steer TEXT to guide the current reply.")
            return
        }
        guard isRunning else {
            // Desktop keeps idle /steer words as a normal next prompt, not an executor command.
            queuesNextSend = true
            send(text)
            appendSlashRow(command: shown, output: "No reply was running. Sent your words as the next message.")
            return
        }
        let steer = beginSteer(shown: text)
        do {
            // AuthorityWire.turnControls adds this session's execution_generation at the wire boundary.
            let result = try await sessionCall("session.steer", timeout: .seconds(20), runtime: .required) { _ in
                ["text": .string(text)]
            }
            if result["status"]?.string == "queued" {
                updateMessage(steer.localId) { $0.isPending = false }
                changes.markState()
                scheduleFlush()
                appendSlashRow(command: shown, output: "Steered next tool call.")
                return
            }
            turn.correctionIds.remove(steer.localId)
            removeMessage(steer.localId)
            unsealSteer(steer)
            menus.hooks.prefill?(text)
            appendSlashRow(command: shown, output: "The reply no longer accepts steering. Your words are back in the composer.")
        } catch {
            // Unknown delivery must not automatically become another prompt.
            turn.correctionIds.remove(steer.localId)
            updateMessage(steer.localId) { $0.isPending = false }
            changes.markState()
            scheduleFlush()
            appendSlashRow(command: shown, output: "Couldn’t confirm steering: \(MenusError.text(error))")
        }
    }
}

import Foundation

extension HQWorkflows {
    nonisolated struct Repository: Codable, Sendable {
        var name = ""
        var id = ""
        var event = "push"
    }
}

extension HQWorkflows.Draft {
    nonisolated var mail: Bool { trigger == "gmail" }
    nonisolated var repository: Bool { trigger == "github" }
    nonisolated var webhook: Bool { trigger == "webhook" || repository }

    nonisolated mutating func selectTrigger(_ value: String, owner: String) {
        trigger = value
        delivery = "chat"
        channel = ""
        sender = ""
        github = repository ? .init() : nil
        for i in steps.indices {
            steps[i].notion = nil
            if mail {
                steps[i].botId = owner
                steps[i].approval = true
            }
        }
    }
}

import SwiftUI

struct MarketAgentDetail: View {
    let id: String
    @Bindable var model: MarketAgentsModel

    var body: some View {
        List {
            if let entry = model.catalog?.entries.first(where: { $0.id == id }) {
                overview(entry)
                if let reason = model.restriction, !model.mustRefresh {
                    Label(reason, systemImage: "info.circle").foregroundStyle(Color.hqLabel2)
                }
                if model.mustRefresh { MarketAgentStatus(model: model) }
                if model.review == nil, let message = model.failure {
                    Label(message, systemImage: "exclamationmark.circle").foregroundStyle(Color.hqLabel)
                }
                copies(entry)
                if model.catalog?.recalledIDs.contains(id) == true && !model.copies(for: id).contains(where: { $0.recall != nil }) {
                    Label("Removed from the catalog", systemImage: "exclamationmark.triangle")
                } else if model.restriction == nil && !entry.reviewed {
                    Label("Hermes did not provide a complete listing for review.", systemImage: "info.circle")
                }
                if model.canReview(entry) {
                    Button {
                        model.beginReview(id)
                    } label: {
                        let title = model.instructionsOnly ? "Add as Bot" : model.copies(for: id).isEmpty ? "Add agent" : "Add another copy"
                        Label(hqText(title), systemImage: "plus").frame(maxWidth: .infinity)
                    }
                    .hqButton(.primary, size: .large)
                    .disabled(model.loading || model.saving)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("market-agents.review")
                }
                if model.restriction == nil && model.instructionsOnly {
                    if entry.reviewed && !model.canReview(entry) && model.catalog?.recalledIDs.contains(id) == false {
                        Label("HQ has no verified instructions for this release.", systemImage: "info.circle")
                            .foregroundStyle(Color.hqLabel2)
                    }
                    MarketAgentUpdate(model: model)
                }
                if let instructions = entry.instructions {
                    Section("Getting started") { Text(instructions) }
                }
                lines("Conversation starters", entry.starters, selectable: true)
                if let job = entry.job { Section("What I do") { Text(job) } }
                if let limits = entry.limits { Section("Out of scope") { Text(limits) } }
                publisher(entry)
                MarketAgentAccess(entry: entry)
                lines("Skills and playbooks", entry.skills)
                if !entry.routines.isEmpty {
                    Section {
                        ForEach(entry.routines.indices, id: \.self) { index in
                            Label { MarketAgentLine(line: entry.routines[index]) } icon: { Image(systemName: "pause.circle") }
                        }
                    } header: { Text("Routines") } footer: {
                        Text("New routines start paused. They run only after you turn them on.")
                    }
                }
            } else if model.catalog != nil {
                ContentUnavailableView("This agent isn’t listed", systemImage: "person.crop.circle.badge.questionmark")
            } else {
                MarketAgentStatus(model: model)
            }
        }
        .hqGroupedPage()
        .listStyle(.insetGrouped)
        .task { if model.catalog == nil { await model.refresh() } }
        .refreshable { await model.refresh() }
        .accessibilityIdentifier("market-agents.detail")
        .sheet(item: Binding(get: { model.review }, set: { if $0 == nil { model.cancelReview() } })) { entry in
            MarketAgentReview(entry: entry, model: model)
        }
    }

    private func overview(_ entry: MarketAgent) -> some View {
        Section {
            VStack(alignment: .leading, spacing: dp(10)) {
                MarketAgentPortrait(entry: entry)
                    .frame(maxWidth: dp(380))
                    .clipShape(RoundedRectangle(cornerRadius: HQShape.radius(14, .card), style: .continuous))
                    .frame(maxWidth: .infinity)
                Text(entry.title).font(Font.hq(.title2, weight: .hqBold)).accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .horizontal) {
                    HStack { MarketAgentTier(entry: entry); Text(entry.maintainer) }
                    VStack(alignment: .leading) { MarketAgentTier(entry: entry); Text(entry.maintainer) }
                }.font(Font.hq(.subheadline)).foregroundStyle(Color.hqLabel2)
                if !entry.summary.isEmpty { Text(entry.summary).font(Font.hq(.body)) }
            }.padding(.vertical, dp(6))
        }
    }

    @ViewBuilder private func copies(_ entry: MarketAgent) -> some View {
        let basic = model.basicBots.filter { $0.catalogID == entry.id }
        if !basic.isEmpty {
            Section("Bots with instructions only") {
                ForEach(basic) { bot in
                    Button {
                        Task { await model.open(bot) }
                    } label: {
                        HStack {
                            Label(bot.name, systemImage: "checkmark.circle.fill").foregroundStyle(Color.hqLabel)
                            Spacer()
                            Label("Open", systemImage: "bubble.left").foregroundStyle(Color.hqTint)
                        }.frame(minHeight: 44)
                    }
                    .accessibilityIdentifier("market-agents.open." + bot.name)
                    if model.added?.name == bot.name {
                        ForEach(model.warnings, id: \.self) { note in
                            Label(note, systemImage: "exclamationmark.triangle")
                        }
                    }
                }
            }
        }
        let copies = model.copies(for: entry.id)
        if !copies.isEmpty {
            Section("Installed on \(model.client.account.label)") {
                ForEach(copies) { copy in
                    if let recall = copy.recall {
                        Label { MarketAgentLine(line: .init(title: copy.name, detail: recall)) }
                            icon: { Image(systemName: "exclamationmark.triangle") }
                    } else {
                        Button {
                            Task { await model.open(copy) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: dp(4)) {
                                    Text(copy.displayName ?? copy.name).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
                                    let subtitle = [copy.displayName == nil ? nil : copy.name, copy.version].compactMap { $0 }
                                    if !subtitle.isEmpty {
                                        Text(subtitle.joined(separator: " · ")).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
                                    }
                                }
                                Spacer()
                                Label("Open", systemImage: "bubble.left").foregroundStyle(Color.hqTint)
                            }.frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("market-agents.open." + copy.name)
                    }
                    if model.added?.name == copy.name {
                        Label("Agent added. Set up any required keys and apps before chatting.", systemImage: "checkmark.circle.fill")
                            .font(Font.hq(.subheadline)).accessibilityIdentifier("market-agents.added")
                        ForEach(model.warnings.indices, id: \.self) { index in
                            Label(model.warnings[index], systemImage: "exclamationmark.triangle")
                        }
                    }
                }
            }
        }
    }

    private func publisher(_ entry: MarketAgent) -> some View {
        Section("Publisher and release") {
            MarketAgentTier(entry: entry)
            switch entry.tier {
            case "official": Text("Nous Research makes and maintains this agent.")
            case "verified": Text("Nous verified the publisher behind this product or service.")
            case "community": Text("A community author made this agent. Nous reviewed the listed release.")
            default: Text("The catalog didn’t identify the publisher’s trust level.")
            }
            if !entry.maintainer.isEmpty { LabeledContent("Maintainer", value: entry.maintainer) }
            if let version = entry.version { LabeledContent("Version", value: version) }
            if let sha = entry.sha { LabeledContent("Revision", value: String(sha.prefix(12))) }
        }
    }

    @ViewBuilder private func lines(_ title: String, _ items: [MarketAgent.Line], selectable: Bool = false) -> some View {
        if !items.isEmpty {
            Section(hqText(title)) {
                ForEach(items.indices, id: \.self) { index in
                    if selectable { MarketAgentLine(line: items[index]).textSelection(.enabled) }
                    else { MarketAgentLine(line: items[index]) }
                }
            }
        }
    }
}

private struct MarketAgentLine: View {
    let line: MarketAgent.Line

    var body: some View {
        VStack(alignment: .leading, spacing: dp(4)) {
            Text(line.title).font(Font.hq(.headline)).foregroundStyle(Color.hqLabel)
            if !line.detail.isEmpty { Text(line.detail).font(Font.hq(.subheadline)) }
            if let note = line.note { Text(note).font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, dp(4))
    }
}

private struct MarketAgentAccess: View {
    let entry: MarketAgent

    var body: some View {
        Section {
            if let version = entry.requiresHermes { LabeledContent("Requires Hermes", value: version) }
            if !entry.toolsets.isEmpty {
                MarketAgentLine(line: .init(title: hqText("Toolsets"), detail: entry.toolsets.joined(separator: ", ")))
            }
            ForEach(entry.requirements.indices, id: \.self) { index in
                MarketAgentLine(line: entry.requirements[index])
            }
            if let note = entry.serverNote { Text(note) }
            Text("A new agent can use the gateway’s built-in tools, which may include files, the terminal and the browser. Review access before connecting accounts.")
                .font(Font.hq(.footnote)).foregroundStyle(Color.hqLabel2)
        } header: { Text("Tools and requirements") }
    }
}

private struct MarketAgentReview: View {
    let entry: MarketAgent
    @Bindable var model: MarketAgentsModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Agent", value: entry.title)
                    LabeledContent("Gateway", value: model.client.account.label)
                    LabeledContent("Publisher", value: [entry.maintainer, entry.tierTitle].filter { !$0.isEmpty }.joined(separator: " · "))
                    if let version = entry.version { LabeledContent("Version", value: version) }
                    if let sha = entry.sha { LabeledContent("Revision", value: String(sha.prefix(12))) }
                }
                Section {
                    TextField("Profile name", text: $model.name)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.asciiCapable)
                        .disabled(model.saving).accessibilityIdentifier("market-agents.name")
                    if let message = model.validation {
                        Label(message, systemImage: "exclamationmark.circle").font(Font.hq(.footnote))
                    }
                } header: { Text("New profile name") } footer: {
                    Text("Hermes creates a separate Bot with empty chats. No API keys are copied. Your current Bot stays selected.")
                }
                if model.instructionsOnly {
                    Section("Instructions only") {
                        Text("This Bot uses the agent’s instructions and your gateway’s default tools. These may include files, the terminal and the browser.")
                        Text("The agent’s skills, connections and routines won’t be installed.")
                        Text("Hermes may still use shared sign-ins on this gateway.")
                        if let text = model.instructions {
                            DisclosureGroup("Read instructions") {
                                Text(verbatim: text).font(Font.hq(.subheadline)).textSelection(.enabled)
                            }
                        } else if model.failure != nil {
                            Button("Try again") { Task { await model.prepareInstructions() } }
                        } else if model.restriction == nil {
                            ProgressView("Verifying instructions…")
                        }
                    }
                } else {
                    if !entry.routines.isEmpty {
                        Label("All routines start paused.", systemImage: "pause.circle")
                    }
                    MarketAgentAccess(entry: entry)
                }
                Section {
                    if let message = model.failure ?? model.restriction {
                        Label(message, systemImage: "exclamationmark.circle")
                    }
                    Button {
                        Task { await model.confirm() }
                    } label: {
                        if model.saving { ProgressView("Adding agent…").frame(maxWidth: .infinity) }
                        else { Text(model.instructionsOnly ? "Add with instructions only" : "Add agent").frame(maxWidth: .infinity) }
                    }
                    .hqButton(.primary, size: .large)
                    .disabled(model.saving || model.validation != nil || model.restriction != nil
                              || (model.instructionsOnly && model.instructions == nil))
                    .accessibilityIdentifier("market-agents.confirm")
                }
            }
            .hqGroupedPage()
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Review agent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelReview() }.disabled(model.saving)
                        .accessibilityIdentifier("market-agents.cancel")
                }
            }
        }
        .task { await model.prepareInstructions() }
        .interactiveDismissDisabled(model.saving)
    }
}

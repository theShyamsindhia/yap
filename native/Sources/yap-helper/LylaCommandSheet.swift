import SwiftUI

struct LylaCommandSheet: View {
    @ObservedObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var editor: Editor?
    @State private var error: String?
    @State private var saving = false
    @State private var delete: EventHook?
    @State private var test = ""

    struct Editor {
        let prior: EventHook?
        let id: String
        var draft: LylaTrigger

        init(_ hook: EventHook? = nil) {
            prior = hook
            id = hook?.id ?? UUID().uuidString.lowercased()
            draft = hook?.lyla ?? LylaTrigger()
        }
    }

    init(store: AppStore, editor: Editor? = nil) {
        self.store = store
        _editor = State(initialValue: editor)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(editor == nil ? "Custom commands" : editor?.prior == nil ? "New command" : "Review command")
                    .font(.title2.bold())
                Spacer()
                if editor == nil {
                    Button { edit(nil) } label: { Label("New Command", systemImage: "plus") }
                }
            }.padding(20)
            Divider()
            if let draft = Binding($editor) {
                editForm(draft)
            } else {
                list
            }
            Divider()
            HStack {
                if let error {
                    Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                } else if let editor, !test.isEmpty {
                    Text(preview(editor)).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if let editor {
                    Button("Cancel") { self.editor = nil; error = nil }.keyboardShortcut(.cancelAction)
                    Button("Save & Approve") { save(editor) }
                        .buttonStyle(.borderedProminent)
                        .disabled(editor.draft.phrase.isEmpty || editor.draft.value.isEmpty)
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }.padding(16)
        }
        .disabled(saving)
        .frame(width: 520, height: 530)
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("Remove this voice command?", isPresented: Binding(
            get: { delete != nil }, set: { if !$0 { delete = nil } }
        ), presenting: delete) { item in
            Button("Remove Command", role: .destructive) { change(item, enabled: nil) }
        }
        .onAppear { store.reloadLylaCommands?() }
    }

    private func edit(_ hook: EventHook?) {
        test = ""
        error = nil
        editor = Editor(hook)
    }

    private var list: some View {
        let snapshot = store.lylaCommands
        return Form {
            Section {
                if snapshot.failedClosed || snapshot.invalidEntryCount > 0 {
                    Text(snapshot.loadError ?? "Invalid command file. Commands are paused.").foregroundStyle(.red)
                } else if !snapshot.document.enabled || !store.config.hooksEnabled {
                    Text("Commands are paused. Turn on Event Hooks in Settings to use them.")
                } else if !store.config.lylaEnabled || !store.config.ambientEnabled {
                    Text("You can prepare commands now. To use them, enable Ambient recording and “Listen for voice commands”.")
                } else {
                    Text("Say the command on its own. You can require “Hey Lyla” for individual commands. Anyone nearby can trigger an approved action.")
                }
            }
            if snapshot.document.hooks.isEmpty {
                ContentUnavailableView("No commands yet", systemImage: "waveform",
                    description: Text("Create a command like “open my calendar” and choose the app to launch."))
            } else {
                Section {
                    ForEach(snapshot.document.hooks) { hook in
                        if let trigger = hook.lyla { row(hook, trigger) }
                    }
                } footer: {
                    Text("Commands submitted by an agent need your approval. Editing the action or its matching rules requires a new approval.")
                }
            }
        }.formStyle(.grouped)
    }

    private func row(_ hook: EventHook, _ trigger: LylaTrigger) -> some View {
        let approved = store.lylaCommands.approvals[hook.id]?.isApproved == true
        let recent = store.lylaCommands.recentRuns.first { $0.hookId == hook.id }
        return HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text((trigger.requiresWake ? "Hey Lyla, " : "") + trigger.phrase).fontWeight(.medium)
                Text(trigger.action.label + " · " + (trigger.mode == .exact ? "Exact" : "Semantic ≥ " + String(format: "%.2f", trigger.threshold)))
                    .font(.caption).foregroundStyle(.secondary)
                if let reason = hook.autoDisabledReason {
                    Text(reason).foregroundStyle(.orange).font(.caption)
                } else if let recent, approved {
                    Text("Last run · " + recent.status.label).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(approved ? "Edit" : "Review") { edit(hook) }
            if approved {
                Toggle("Enabled", isOn: Binding(
                    get: { hook.enabled && hook.autoDisabledReason == nil },
                    set: { change(hook, enabled: $0) }
                )).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Button { delete = hook } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).accessibilityLabel("Remove command")
        }
    }

    private func editForm(_ item: Binding<Editor>) -> some View {
        let draft = item.draft
        let trigger = draft.wrappedValue
        return Form {
            Section {
                TextField("Phrase", text: draft.phrase, prompt: Text("open Calendar"))
                Toggle("Require “Hey Lyla” first", isOn: draft.requiresWake)
                Picker("Match", selection: draft.mode) {
                    Text("Exact").tag(LylaTrigger.Mode.exact)
                    Text("Semantic").tag(LylaTrigger.Mode.semantic)
                }.pickerStyle(.segmented)
                if trigger.mode == .semantic {
                    Picker("Minimum score", selection: draft.threshold) {
                        ForEach([90, 92, 94, 96, 98, 100], id: \.self) { n in
                            Text(String(format: "%.2f", Double(n) / 100)).tag(Double(n) / 100)
                        }
                        if ![0.90, 0.92, 0.94, 0.96, 0.98, 1.0].contains(trigger.threshold) {
                            Text(String(trigger.threshold)).tag(trigger.threshold)
                        }
                    }
                }
            } footer: {
                if trigger.mode == .semantic {
                    Text("English paraphrases only. A higher score is stricter. 0.94 allows “launch Calendar” for “open Calendar”. 1.00 requires the same words.")
                } else {
                    Text("Say the whole phrase. Capitalization and final punctuation are ignored.")
                }
            }
            Section {
                Picker("Action", selection: draft.action) {
                    ForEach(LylaTrigger.Action.allCases, id: \.self) { Text($0.label).tag($0) }
                }.onChange(of: trigger.action) { _, _ in draft.value.wrappedValue = "" }
                TextField("Target", text: draft.value, prompt: Text(trigger.action.placeholder), axis: .vertical)
                    .labelsHidden().font(trigger.action == .shell ? .body.monospaced() : .body)
                    .lineLimit(1...).fixedSize(horizontal: false, vertical: true)
                TextField("Test without running", text: $test,
                          prompt: Text(trigger.requiresWake ? "Hey Lyla, …" : "Type a phrase"))
            } footer: {
                Text(trigger.action == .shell
                    ? "Anyone nearby can run this as you in /bin/sh. Review the entire command. Spoken text stays out of the shell."
                    : "This action runs immediately after a match. Only approve actions you trust other voices to trigger.")
            }
        }.formStyle(.grouped)
    }

    private func preview(_ item: Editor) -> String {
        do {
            let proposed = try item.draft.hook(id: item.id)
            let others = store.lylaCommands.activeLylaCommands.filter { $0.id != item.id }
            let rules = LylaTrigger.rules(others + [proposed])
            guard let match = LylaMatcher.match(test, rules: rules) else { return "No unique match" }
            return match.id == item.id ? String(format: "Matches this command · %.2f", match.score) : "Matches a different command"
        } catch { return error.localizedDescription }
    }

    private func save(_ item: Editor) {
        write { commands in
            try commands.saveLyla(item.draft, id: item.id, replacing: item.prior, approve: true)
        }
    }

    private func change(_ expected: EventHook, enabled: Bool?) {
        write { commands in
            try commands.mutate { doc in
                guard let i = doc.hooks.firstIndex(of: expected) else {
                    throw HookStoreError(message: "The command changed. Try again.")
                }
                if let enabled {
                    doc.hooks[i].enabled = enabled
                    if enabled { doc.hooks[i].autoDisabledReason = nil }
                } else { doc.hooks.remove(at: i) }
            }
        }
    }

    private func write(_ update: @escaping @Sendable (HookStore) throws -> Void) {
        error = nil
        saving = true
        Task {
            do {
                try await Task.detached { try update(.lylaCommands) }.value
                editor = nil
            } catch { self.error = error.localizedDescription }
            saving = false
            store.reloadLylaCommands?()
        }
    }
}

import SwiftUI
import YapCore

/// Settings → Mac Sync: find a Mac on Wi-Fi or by Tailscale host, pair with a PIN, and sync.
struct MacSyncView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    @State private var manualHost: String = ""
    @State private var isChecking = false
    @State private var connectError: String?
    @State private var pairingTarget: PairingTarget?
    @State private var isConfirmingUnpair = false
    @State private var extraHostSave: Task<Void, Never>?

    struct PairingTarget: Identifiable {
        let endpoint: YapSyncEndpoint
        let macName: String
        let pairingActive: Bool

        var id: String { endpoint.displayName }
    }

    var body: some View {
        Form {
            if sync.isPaired {
                pairedSections
            } else {
                unpairedSections
            }
        }
        .navigationTitle("Mac Sync")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable {
            if sync.isPaired {
                await sync.syncNow(full: true)
            } else {
                // Look again for Macs on this network.
                sync.stopBrowsing()
                sync.startBrowsing()
            }
        }
        .onAppear {
            if manualHost.isEmpty {
                manualHost = savedExtraHost
            }
            if !sync.isPaired {
                sync.startBrowsing()
            }
        }
        .onDisappear {
            sync.stopBrowsing()
            // Leaving the screen keeps what was typed, without a Done on the keyboard.
            extraHostSave?.cancel()
            if sync.isPaired {
                saveExtraHost(isFinal: true)
            }
        }
        .onChange(of: model.settings.macCompanionHost) { old, new in
            // The Mac reported its Tailscale address and Yap filled it in. Show it, unless
            // something else is being typed into the field right now.
            let previous = YapExtraHostDraft.display(host: old, port: model.settings.macCompanionPort)
            if manualHost.isEmpty || manualHost == old || manualHost == previous {
                manualHost = savedExtraHost
            }
        }
        .onChange(of: sync.isPaired) { _, paired in
            if paired {
                sync.stopBrowsing()
            } else {
                sync.startBrowsing()
            }
        }
        .sheet(item: $pairingTarget) { target in
            PairingSheet(target: target)
                .environmentObject(sync)
                // Medium leaves the Mac's PIN prompt in mind; large is there for big text.
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: - Paired

    @ViewBuilder
    private var pairedSections: some View {
        Section {
            LabeledContent("Mac", value: sync.state.macName ?? "Mac")

            // Status and the button that changes it, in one row.
            Button {
                Task {
                    await sync.syncNow(full: true)
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sync Now")
                        TimelineView(.periodic(from: .now, by: 20)) { context in
                            Text(statusText(now: context.date))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if sync.activity == .syncing {
                        ProgressView()
                            .tint(YapTheme.textSecondary)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(sync.activity == .syncing)
            .accessibilityIdentifier("mac_sync_now")
        } footer: {
            if case .failed(let message) = sync.activity {
                Text(message)
            }
        }

        Section {
            Toggle("Sync Automatically", isOn: Binding(
                get: { model.settings.autoSyncEnabled },
                set: { model.settings.autoSyncEnabled = $0; model.saveSettings() }
            ))
        } footer: {
            Text("Dictations, vocabulary, snippets and ambient turns sync after each dictation, after edits, and when you open Yap. Data goes straight to your Mac over your own network.")
        }

        Section {
            Toggle("Sync Diagnostic Logs", isOn: Binding(
                get: { model.settings.syncDiagnosticLogsToMac },
                set: { model.settings.syncDiagnosticLogsToMac = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("mac_sync_diagnostic_logs")
        } footer: {
            Text("Sends diagnostic events (no transcripts) to ~/Library/Logs/yap/iphone.log on your Mac.")
        }

        Section {
            TextField("mac-studio.tailnet.ts.net", text: $manualHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit {
                    extraHostSave?.cancel()
                    saveExtraHost(isFinal: true)
                }
                .onChange(of: manualHost) { _, _ in
                    scheduleExtraHostSave()
                }
                .accessibilityIdentifier("mac_sync_extra_host_field")
        } header: {
            Text("Away From This Wi-Fi")
        } footer: {
            if isExtraHostDraftInvalid {
                Text("That doesn't look like an address yet. \(savedExtraHost.isEmpty ? "Nothing is saved." : "Still using \(savedExtraHost).")")
            } else {
                Text("Optional. Your Mac's Tailscale name or address, used when it can't be found on the local network. Yap fills this in when your Mac is on Tailscale.")
            }
        }

        Section {
            Button("Unpair This Mac", role: .destructive) {
                isConfirmingUnpair = true
            }
            .confirmationDialog(
                "Unpair \(sync.state.macName ?? "this Mac")?",
                isPresented: $isConfirmingUnpair,
                titleVisibility: .visible
            ) {
                Button("Unpair", role: .destructive) {
                    sync.unpair()
                }
            } message: {
                Text("Nothing already synced is deleted from either device.")
            }
        }
    }

    private func statusText(now: Date) -> String {
        switch sync.activity {
        case .syncing:
            return "Syncing…"
        case .failed:
            return sync.state.lastSyncedAt == nil
                ? "Not synced yet"
                : YapSyncStatusFormatter.syncedLabel(lastSyncedAt: sync.state.lastSyncedAt, now: now)
        case .idle:
            return YapSyncStatusFormatter.syncedLabel(lastSyncedAt: sync.state.lastSyncedAt, now: now)
        }
    }

    // MARK: - Not Paired

    @ViewBuilder
    private var unpairedSections: some View {
        Section {
            if sync.discovered.isEmpty {
                HStack(spacing: 10) {
                    if sync.browseError == nil {
                        ProgressView()
                            .tint(YapTheme.textSecondary)
                    }
                    Text(sync.browseError ?? "Looking for Macs running Yap…")
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(sync.discovered) { mac in
                    Button {
                        connect(to: mac.endpoint)
                    } label: {
                        HStack {
                            Label(mac.name, systemImage: "desktopcomputer")
                                .foregroundStyle(YapTheme.textPrimary)
                            Spacer()
                            Text("Pair")
                                .fontWeight(.medium)
                                .foregroundStyle(YapTheme.textPrimary)
                        }
                    }
                    .disabled(isChecking)
                }
            }
        } header: {
            Text("On This Wi-Fi")
        } footer: {
            Text("On your Mac, open Yap → Settings → iPhone Sync and choose Pair iPhone to show a 6-digit PIN.")
        }

        Section {
            TextField("mac-studio.tailnet.ts.net", text: $manualHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.go)
                .onSubmit(connectManually)
                .accessibilityIdentifier("mac_sync_host_field")

            Button {
                connectManually()
            } label: {
                HStack {
                    Label("Connect", systemImage: "link")
                    if isChecking {
                        Spacer()
                        ProgressView()
                            .tint(YapTheme.textSecondary)
                    }
                }
            }
            .disabled(isChecking || YapSyncEndpoint.parse(manualHost) == nil)
            .accessibilityIdentifier("mac_sync_connect")
        } header: {
            Text("Tailscale or IP Address")
        } footer: {
            if let connectError {
                Text(connectError)
                    .foregroundStyle(YapTheme.danger)
            } else {
                Text("Use this when your Mac isn't on the same Wi-Fi. Port \(String(YapPeerSyncConstants.defaultPort)) is used unless you add one, like host:5000.")
            }
        }

        if let message = sync.state.lastErrorMessage {
            Section {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Away From This Wi-Fi

    /// The saved extra host as the field shows it, with its port when that is a custom one.
    private var savedExtraHost: String {
        YapExtraHostDraft.display(host: model.settings.macCompanionHost, port: model.settings.macCompanionPort)
    }

    /// Something is typed that is not an address. It is not saved, and nothing is cleared.
    private var isExtraHostDraftInvalid: Bool {
        let draft = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return !draft.isEmpty && YapSyncEndpoint.parse(draft) == nil
    }

    /// Saves a moment after typing stops, so there is no Save button to forget.
    private func scheduleExtraHostSave() {
        extraHostSave?.cancel()
        extraHostSave = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            saveExtraHost(isFinal: false)
        }
    }

    /// - Parameter isFinal: the field was submitted or the screen was left. Only then does
    ///   an emptied field clear the saved host, and only then is the new address tried.
    private func saveExtraHost(isFinal: Bool) {
        let resolution = YapExtraHostDraft.resolve(
            draft: manualHost,
            savedHost: model.settings.macCompanionHost,
            savedPort: model.settings.macCompanionPort,
            isFinal: isFinal
        )
        switch resolution {
        case .keep:
            return
        case .clear:
            model.settings.macCompanionHost = ""
            model.settings.macCompanionPort = YapPeerSyncConstants.defaultPort
            model.saveSettings()
        case .save(let host, let port):
            model.settings.macCompanionHost = host
            model.settings.macCompanionPort = port
            model.saveSettings()
            if isFinal {
                Task {
                    await sync.syncNow(full: false)
                }
            }
        }
    }

    private func connectManually() {
        guard let endpoint = YapSyncEndpoint.parse(manualHost) else {
            connectError = YapPeerSyncError.invalidEndpoint.errorDescription
            return
        }
        model.settings.macCompanionHost = endpoint.name
        model.settings.macCompanionPort = endpoint.port
        model.saveSettings()
        connect(to: endpoint)
    }

    private func connect(to endpoint: YapSyncEndpoint) {
        guard !isChecking else { return }
        isChecking = true
        connectError = nil
        Task {
            defer { isChecking = false }
            do {
                let ping = try await sync.probe(endpoint)
                pairingTarget = PairingTarget(
                    endpoint: endpoint,
                    macName: ping.macName,
                    pairingActive: ping.pairingActive
                )
            } catch let error as YapPeerSyncError {
                connectError = error.errorDescription
            } catch {
                connectError = "Couldn't reach that Mac."
            }
        }
    }
}

// MARK: - PIN Pairing

private struct PairingSheet: View {
    let target: MacSyncView.PairingTarget

    @EnvironmentObject private var sync: YapSyncManager
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isPinFocused: Bool
    @State private var pin: String = ""
    @State private var isPairing = false
    @State private var errorMessage: String?

    private var isPinComplete: Bool {
        pin.count == 6
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("000000", text: $pin)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                        .multilineTextAlignment(.center)
                        .focused($isPinFocused)
                        .onChange(of: pin) { _, value in
                            let digits = String(value.filter(\.isNumber).prefix(6))
                            if digits != value {
                                pin = digits
                            }
                            errorMessage = nil
                        }
                        .accessibilityIdentifier("mac_sync_pin_field")
                } header: {
                    Text("PIN shown on \(target.macName)")
                } footer: {
                    if let errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(YapTheme.danger)
                    } else if !target.pairingActive {
                        Text("On your Mac, open Yap → Settings → iPhone Sync and choose Pair iPhone to show the PIN.")
                    } else {
                        Text("Enter the 6-digit PIN from Yap on your Mac.")
                    }
                }
            }
            .navigationTitle("Pair with Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isPairing {
                        ProgressView()
                            .tint(YapTheme.textSecondary)
                    } else {
                        Button("Pair") { pair() }
                            .disabled(!isPinComplete)
                            .accessibilityIdentifier("mac_sync_pair_button")
                    }
                }
            }
            .onAppear {
                // Bring the number pad up only when the Mac is showing a PIN to type in.
                // Otherwise the instructions under the field are what needs reading first.
                isPinFocused = target.pairingActive
            }
        }
    }

    private func pair() {
        guard isPinComplete, !isPairing else { return }
        isPairing = true
        errorMessage = nil
        Task {
            defer { isPairing = false }
            do {
                try await sync.pair(with: target.endpoint, pin: pin)
                YapHaptics.success()
                dismiss()
            } catch let error as YapPeerSyncError {
                errorMessage = error == .unauthorized
                    ? "That PIN didn't match or has expired. Choose Pair iPhone on your Mac for a new one."
                    : error.errorDescription
                YapHaptics.warning()
            } catch {
                errorMessage = "Pairing failed. Try again."
            }
        }
    }
}

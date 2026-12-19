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
        .onAppear {
            if manualHost.isEmpty {
                manualHost = model.settings.macCompanionHost
            }
            if !sync.isPaired {
                sync.startBrowsing()
            }
        }
        .onDisappear {
            sync.stopBrowsing()
        }
        .onChange(of: model.settings.macCompanionHost) { old, new in
            // The Mac reported its Tailscale address and Yap filled it in. Show it, unless
            // something else is being typed into the field right now.
            if manualHost.isEmpty || manualHost == old {
                manualHost = new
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
                .presentationDetents([.medium])
        }
    }

    // MARK: - Paired

    @ViewBuilder
    private var pairedSections: some View {
        Section {
            LabeledContent("Mac", value: sync.state.macName ?? "Mac")
            if let endpoint = sync.state.endpoint {
                LabeledContent("Address", value: endpoint.displayName)
            }
            LabeledContent("Status") {
                HStack(spacing: 8) {
                    if sync.activity == .syncing {
                        ProgressView()
                            .tint(YapTheme.textSecondary)
                            .controlSize(.small)
                    }
                    TimelineView(.periodic(from: .now, by: 20)) { context in
                        Text(statusText(now: context.date))
                    }
                }
            }
            .accessibilityIdentifier("mac_sync_status")
        } footer: {
            if case .failed(let message) = sync.activity {
                Text(message)
            }
        }

        Section {
            Button {
                Task {
                    await sync.syncNow(full: true)
                }
            } label: {
                Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(sync.activity == .syncing)
            .accessibilityIdentifier("mac_sync_now")

            Toggle("Sync Automatically", isOn: Binding(
                get: { model.settings.autoSyncEnabled },
                set: { model.settings.autoSyncEnabled = $0; model.saveSettings() }
            ))
        } footer: {
            Text("Dictations, vocabulary, snippets and ambient turns sync after each dictation, after edits, and when you open Yap. Data goes straight to your Mac over your own network.")
        }

        Section {
            Toggle("Auto-Paste to Mac", isOn: Binding(
                get: { model.settings.autoPasteToMacEnabled },
                set: { model.settings.autoPasteToMacEnabled = $0; model.saveSettings() }
            ))
            .accessibilityIdentifier("mac_sync_auto_paste")
        } header: {
            Text("Action Button")
        } footer: {
            Text("When you dictate with the Action Button, Yap pastes the text into whatever you're typing in on \(sync.state.macName ?? "your Mac"). It's always copied to this iPhone's clipboard too, and when your Mac isn't in reach that's all that happens.")
        }

        Section {
            TextField("mac-studio.tailnet.ts.net", text: $manualHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit(saveExtraHost)
                .accessibilityIdentifier("mac_sync_extra_host_field")
        } header: {
            Text("Away From This Wi-Fi")
        } footer: {
            Text("Optional. Your Mac's Tailscale name or address, used when it can't be found on the local network. Yap fills this in when your Mac is on Tailscale.")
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

    private func saveExtraHost() {
        let parsed = YapSyncEndpoint.parse(manualHost)
        model.settings.macCompanionHost = parsed?.name ?? ""
        model.settings.macCompanionPort = parsed?.port ?? YapPeerSyncConstants.defaultPort
        model.saveSettings()
        if parsed != nil {
            Task {
                await sync.syncNow(full: false)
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
                isPinFocused = true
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

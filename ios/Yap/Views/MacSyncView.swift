import SwiftUI
import YapCore

/// Settings → Mac Sync: every paired Mac, which one is the Primary Sync & Auto-Paste Mac,
/// and pairing another. With no Mac paired it finds one on Wi-Fi or by Tailscale host.
struct MacSyncView: View {
    @EnvironmentObject private var model: YapAppModel
    @EnvironmentObject private var sync: YapSyncManager

    @State private var pairingTarget: MacPairingTarget?
    @State private var isPairingAnother = false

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
                await sync.checkCompute()
            } else {
                // Look again for Macs on this network.
                sync.stopBrowsing()
                sync.startBrowsing()
            }
        }
        .onAppear {
            if sync.isPaired {
                sync.checkComputeIfStale()
            } else {
                sync.startBrowsing()
            }
        }
        .onDisappear {
            if !isPairingAnother {
                sync.stopBrowsing()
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
            MacPinSheet(target: target)
                .environmentObject(sync)
                // Medium leaves the Mac's PIN prompt in mind; large is there for big text.
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $isPairingAnother) {
            PairMacSheet()
                .environmentObject(sync)
        }
    }

    // MARK: - Paired

    @ViewBuilder
    private var pairedSections: some View {
        Section {
            ForEach(sync.pairedMacs) { mac in
                NavigationLink {
                    PairedMacDetailView(macID: mac.id)
                } label: {
                    PairedMacRow(mac: mac, probe: sync.computeProbes[mac.id])
                }
                .accessibilityIdentifier("mac_sync_mac_\(mac.macName)")
            }

            Button {
                isPairingAnother = true
            } label: {
                Label("Pair Another Mac", systemImage: "plus")
            }
            .accessibilityIdentifier("mac_sync_pair_another")
        } header: {
            Text("Paired Macs")
        } footer: {
            Text(pairedFooter)
        }

        Section {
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
            NavigationLink {
                ComputeSettingsView()
            } label: {
                LabeledContent {
                    Text(sync.computeBadge)
                } label: {
                    YapRowLabel("Compute", systemImage: "bolt")
                }
            }
            .accessibilityIdentifier("mac_sync_compute")
        } footer: {
            Text("A paired Mac can also transcribe and clean up what you dictate, with its own models.")
        }
    }

    private var pairedFooter: String {
        let primary = sync.primaryMac?.macName ?? "your Mac"
        guard sync.pairedMacs.count > 1 else {
            return "History, vocabulary, Vibes and Auto-Paste go to \(primary)."
        }
        return "History, vocabulary, Vibes and Auto-Paste go to \(primary), the primary. Tap a Mac to make it the primary, set its Tailscale address, or unpair it."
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
        MacDiscoverySections { target in
            pairingTarget = target
        }

        if let message = sync.state.lastErrorMessage {
            Section {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - One Paired Mac in a List

/// A paired Mac as Mac Sync lists it: its name, what it is for, and whether it answers.
struct PairedMacRow: View {
    let mac: YapPairedMac
    let probe: YapMacComputeProbeResult?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: YapMacSymbol.name(for: mac))
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 30)
                .accessibilityHidden(true)
            // Name, what it is for, then whether it answers: each on a line of its own, so
            // a long name is never squeezed by the status beside it.
            VStack(alignment: .leading, spacing: 3) {
                Text(mac.macName)
                Text(role)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let probe {
                    YapReachabilityPill(probe: probe)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var role: String {
        switch (mac.isPrimarySync, mac.computeEnabled) {
        case (true, true): return "Primary Sync & Auto-Paste · Compute"
        case (true, false): return "Primary Sync & Auto-Paste"
        case (false, true): return "Compute"
        case (false, false): return "Paired"
        }
    }
}

/// The symbol for a Mac, going by what its name says it is.
enum YapMacSymbol {
    static func name(for mac: YapPairedMac) -> String {
        name(forName: "\(mac.macName) \(mac.capabilities?.macModel ?? "")")
    }

    /// For a Mac known only by the name it goes by on the network.
    static func name(forName name: String) -> String {
        let text = name.lowercased()
        if text.contains("macbook") || text.contains("laptop") { return "laptopcomputer" }
        if text.contains("studio") { return "macstudio" }
        if text.contains("mini") { return "macmini" }
        if text.contains("mac pro") { return "macpro.gen3" }
        return "desktopcomputer"
    }
}

/// A dot and a few words: "Wi-Fi · 18 ms", "Tailscale · 44 ms", "Offline".
struct YapReachabilityPill: View {
    let probe: YapMacComputeProbeResult

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(probe.isReachable ? YapTheme.success : YapTheme.textTertiary)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(probe.pill)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(probe.pill)
    }
}

// MARK: - One Paired Mac

/// Mac Sync → a Mac: whether it is the primary, whether it is used for compute, its
/// Tailscale address, and unpairing it.
struct PairedMacDetailView: View {
    let macID: UUID

    @EnvironmentObject private var sync: YapSyncManager
    @Environment(\.dismiss) private var dismiss

    @State private var awayHost: String = ""
    @State private var awayHostSave: Task<Void, Never>?
    @State private var isConfirmingUnpair = false

    private var mac: YapPairedMac? {
        sync.pairedMacs.first { $0.id == macID }
    }

    var body: some View {
        Form {
            if let mac {
                sections(for: mac)
            }
        }
        .navigationTitle(mac?.macName ?? "Mac")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let mac, awayHost.isEmpty {
                awayHost = sync.awayHostText(for: mac)
            }
        }
        .onDisappear {
            // Leaving the screen keeps what was typed, without a Done on the keyboard.
            awayHostSave?.cancel()
            saveAwayHost(isFinal: true)
        }
        .onChange(of: mac?.manualHost) { old, _ in
            // The Mac reported its Tailscale address and Yap filled it in. Show it, unless
            // something else is being typed into the field right now.
            guard let mac else { return }
            if awayHost.isEmpty || awayHost == (old ?? "") {
                awayHost = sync.awayHostText(for: mac)
            }
        }
        .task {
            await sync.checkCompute(macID: macID)
        }
    }

    @ViewBuilder
    private func sections(for mac: YapPairedMac) -> some View {
        Section {
            LabeledContent("Status") {
                if let probe = sync.computeProbes[mac.id] {
                    Text(probe.pill)
                        .monospacedDigit()
                } else {
                    ProgressView()
                        .tint(YapTheme.textSecondary)
                }
            }
            if let models = mac.capabilities?.modelSummary, !models.isEmpty {
                LabeledContent("Models", value: models)
            }
            if mac.pairedAt.timeIntervalSince1970 > 0 {
                LabeledContent("Paired", value: mac.pairedAt.formatted(date: .abbreviated, time: .omitted))
            }
        }

        Section {
            if mac.isPrimarySync {
                LabeledContent("Primary Sync & Auto-Paste") {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(YapTheme.accent)
                }
                .accessibilityIdentifier("mac_detail_is_primary")
            } else {
                Button("Make Primary Sync & Auto-Paste Mac") {
                    sync.setPrimarySyncMac(mac.id)
                    YapHaptics.success()
                }
                .accessibilityIdentifier("mac_detail_make_primary")
            }
        } footer: {
            Text(mac.isPrimarySync
                ? "History, vocabulary, snippets, learned corrections, Vibes and Auto-Paste go to this Mac."
                : "History, vocabulary, Vibes and Auto-Paste move to this Mac, and it is synced in full. Your other Macs stay paired for compute.")
        }

        Section {
            Toggle("Use for Compute", isOn: Binding(
                get: { mac.computeEnabled },
                set: { sync.setComputeEnabled($0, for: mac.id) }
            ))
            .accessibilityIdentifier("mac_detail_compute")
        } footer: {
            Text("When on, Yap may send what you dictate to this Mac to be transcribed and cleaned up by its models.")
        }

        Section {
            TextField("mac-studio.tailnet.ts.net", text: $awayHost)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .submitLabel(.done)
                .onSubmit {
                    awayHostSave?.cancel()
                    saveAwayHost(isFinal: true)
                }
                .onChange(of: awayHost) { _, _ in
                    scheduleAwayHostSave()
                }
                .accessibilityIdentifier("mac_sync_extra_host_field")
        } header: {
            Text("Away From This Wi-Fi")
        } footer: {
            if isAwayHostDraftInvalid {
                let saved = sync.awayHostText(for: mac)
                Text("That doesn't look like an address yet. \(saved.isEmpty ? "Nothing is saved." : "Still using \(saved).")")
            } else {
                Text("Optional. This Mac's Tailscale name or address, used when it can't be found on the local network. Yap fills this in when the Mac is on Tailscale.")
            }
        }

        Section {
            Button("Unpair This Mac", role: .destructive) {
                isConfirmingUnpair = true
            }
            .accessibilityIdentifier("mac_detail_unpair")
            .confirmationDialog(
                "Unpair \(mac.macName)?",
                isPresented: $isConfirmingUnpair,
                titleVisibility: .visible
            ) {
                Button("Unpair", role: .destructive) {
                    awayHostSave?.cancel()
                    sync.unpair(macID: mac.id)
                    dismiss()
                }
            } message: {
                Text("Nothing already synced is deleted from either device.")
            }
        }
    }

    // MARK: Away From This Wi-Fi

    /// Something is typed that is not an address. It is not saved, and nothing is cleared.
    private var isAwayHostDraftInvalid: Bool {
        let draft = awayHost.trimmingCharacters(in: .whitespacesAndNewlines)
        return !draft.isEmpty && YapSyncEndpoint.parse(draft) == nil
    }

    /// Saves a moment after typing stops, so there is no Save button to forget.
    private func scheduleAwayHostSave() {
        awayHostSave?.cancel()
        awayHostSave = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            saveAwayHost(isFinal: false)
        }
    }

    /// - Parameter isFinal: the field was submitted or the screen was left. Only then does
    ///   an emptied field clear the saved host, and only then is the new address tried.
    private func saveAwayHost(isFinal: Bool) {
        guard let mac else { return }
        let resolution = YapExtraHostDraft.resolve(
            draft: awayHost,
            savedHost: mac.manualHost ?? "",
            savedPort: mac.manualPort ?? mac.port,
            isFinal: isFinal
        )
        switch resolution {
        case .keep:
            return
        case .clear:
            sync.setAwayHost(nil, for: mac.id)
        case .save(let host, let port):
            sync.setAwayHost(YapSyncEndpoint(host: host, port: port), for: mac.id)
            if isFinal {
                let isPrimary = mac.isPrimarySync
                Task {
                    if isPrimary {
                        await sync.syncNow(full: false)
                    }
                    await sync.checkCompute(macID: mac.id)
                }
            }
        }
    }
}

// MARK: - Finding a Mac

/// A Mac that answered and can be paired with a PIN.
struct MacPairingTarget: Identifiable {
    let endpoint: YapSyncEndpoint
    let macName: String
    let pairingActive: Bool

    var id: String { endpoint.displayName }
}

/// The two ways to find a Mac, as form sections: the ones on this Wi-Fi, and a Tailscale
/// name or an address. Whichever answers is handed to `onFound` to be paired with its PIN.
struct MacDiscoverySections: View {
    let onFound: (MacPairingTarget) -> Void

    @EnvironmentObject private var sync: YapSyncManager

    @State private var manualHost: String = ""
    @State private var isChecking = false
    @State private var connectError: String?

    var body: some View {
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
                    let isPaired = isAlreadyPaired(mac)
                    Button {
                        connect(to: mac.endpoint)
                    } label: {
                        HStack {
                            Label(mac.name, systemImage: YapMacSymbol.name(forName: mac.name))
                                .foregroundStyle(YapTheme.textPrimary)
                            Spacer()
                            Text(isPaired ? "Paired" : "Pair")
                                .fontWeight(isPaired ? .regular : .medium)
                                .foregroundStyle(isPaired ? YapTheme.textSecondary : YapTheme.textPrimary)
                        }
                    }
                    .disabled(isChecking || isPaired)
                    .accessibilityIdentifier("mac_sync_discovered_\(mac.name)")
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
    }

    private func isAlreadyPaired(_ mac: YapDiscoveredMac) -> Bool {
        sync.state.macs.contains { $0.bonjourServiceName?.caseInsensitiveCompare(mac.name) == .orderedSame }
    }

    private func connectManually() {
        guard let endpoint = YapSyncEndpoint.parse(manualHost) else {
            connectError = YapPeerSyncError.invalidEndpoint.errorDescription
            return
        }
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
                onFound(MacPairingTarget(
                    endpoint: endpoint,
                    macName: ping.macName,
                    pairingActive: ping.pairingActive
                ))
            } catch let error as YapPeerSyncError {
                connectError = error.errorDescription
            } catch {
                connectError = "Couldn't reach that Mac."
            }
        }
    }
}

/// "Pair Another Mac": the same two ways to find a Mac, in a sheet, then its PIN.
struct PairMacSheet: View {
    /// Called with the Mac's id once it is paired, just before the sheet goes away.
    var onPaired: ((UUID) -> Void)?

    @EnvironmentObject private var sync: YapSyncManager
    @Environment(\.dismiss) private var dismiss
    @State private var pairingTarget: MacPairingTarget?

    var body: some View {
        NavigationStack {
            Form {
                MacDiscoverySections { target in
                    pairingTarget = target
                }
            }
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .navigationDestination(item: $pairingTarget) { target in
                MacPinForm(target: target) { macID in
                    onPaired?(macID)
                    dismiss()
                }
            }
        }
        .tint(YapTheme.control)
        .onAppear {
            sync.startBrowsing()
        }
        .onDisappear {
            sync.stopBrowsing()
        }
    }
}

extension MacPairingTarget: Hashable {
    static func == (lhs: MacPairingTarget, rhs: MacPairingTarget) -> Bool {
        lhs.endpoint == rhs.endpoint && lhs.macName == rhs.macName
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(endpoint)
        hasher.combine(macName)
    }
}

// MARK: - PIN Pairing

/// The 6-digit PIN for one Mac, in a sheet of its own.
struct MacPinSheet: View {
    let target: MacPairingTarget
    var onPaired: ((UUID) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            MacPinForm(target: target, showsCancel: true) { macID in
                onPaired?(macID)
                dismiss()
            }
        }
        .tint(YapTheme.control)
    }
}

/// The PIN field and its Pair button. Used in a sheet of its own and pushed inside
/// "Pair Another Mac".
struct MacPinForm: View {
    let target: MacPairingTarget
    var showsCancel = false
    let onPaired: (UUID) -> Void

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
            if showsCancel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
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

    private func pair() {
        guard isPinComplete, !isPairing else { return }
        isPairing = true
        errorMessage = nil
        Task {
            defer { isPairing = false }
            do {
                let macID = try await sync.pair(with: target.endpoint, pin: pin)
                YapHaptics.success()
                onPaired(macID)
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

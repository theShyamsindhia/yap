import Combine
import UIKit
import YapCore

/// What the focused field asked of the keyboard: everything the deck is laid out and
/// styled from, and the traits the typing engine decides from.
public struct YapKeyboardFieldContext: Equatable, Sendable {
    public var keyboardType: YapKeyboardType
    public var returnKeyType: YapReturnKeyType
    /// The field's `keyboardAppearance`. `.dark` and `.light` override the app's scheme.
    public var appearance: YapKeyboardAppearanceMode
    public var traits: YapTextFieldTraits
    /// `needsInputModeSwitchKey`: the deck carries a Globe key of its own.
    public var showsGlobe: Bool
    public var showsMic: Bool

    public init(
        keyboardType: YapKeyboardType = .default,
        returnKeyType: YapReturnKeyType = .default,
        appearance: YapKeyboardAppearanceMode = .default,
        traits: YapTextFieldTraits = YapTextFieldTraits(),
        showsGlobe: Bool = false,
        showsMic: Bool = true
    ) {
        self.keyboardType = keyboardType
        self.returnKeyType = returnKeyType
        self.appearance = appearance
        self.traits = traits
        self.showsGlobe = showsGlobe
        self.showsMic = showsMic
    }

    /// Reads a field's traits. Works for a `UITextDocumentProxy` and for any text view.
    ///
    /// Every trait is optional on the protocol: one the host leaves out gets the value a
    /// plain text field would have.
    @MainActor
    public init(inputTraits: any UITextInputTraits, needsInputModeSwitchKey: Bool, showsMic: Bool = true) {
        let keyboardRawValue = (inputTraits.keyboardType ?? .default).rawValue
        let contentType = inputTraits.textContentType.flatMap { $0 }?.rawValue
        self.init(
            keyboardType: YapKeyboardType(uiKeyboardTypeRawValue: keyboardRawValue),
            returnKeyType: YapReturnKeyType(
                uiReturnKeyTypeRawValue: (inputTraits.returnKeyType ?? .default).rawValue
            ),
            appearance: YapKeyboardAppearanceMode(
                uiKeyboardAppearanceRawValue: (inputTraits.keyboardAppearance ?? .default).rawValue
            ),
            traits: YapTextFieldTraits(
                keyboardKind: YapKeyboardKind(uiKeyboardTypeRawValue: keyboardRawValue),
                autocapitalizationKind: inputTraits.autocapitalizationType.map {
                    YapAutocapitalizationKind(uiAutocapitalizationTypeRawValue: $0.rawValue)
                },
                autocorrectionEnabled: inputTraits.autocorrectionType != .no,
                spellCheckingEnabled: inputTraits.spellCheckingType != .no,
                smartQuotesEnabled: inputTraits.smartQuotesType != .no,
                smartDashesEnabled: inputTraits.smartDashesType != .no,
                smartInsertDeleteEnabled: inputTraits.smartInsertDeleteType != .no,
                isSecureTextEntry: inputTraits.isSecureTextEntry ?? false,
                isCodeOrIdentifierField: YapTextFieldTraits.isIdentifierContentType(contentType),
                enablesReturnKeyAutomatically: inputTraits.enablesReturnKeyAutomatically ?? false
            ),
            showsGlobe: needsInputModeSwitchKey,
            showsMic: showsMic
        )
    }
}

/// One keyboard's typing: the text bridge, Track A2's coordinator, and the QuickType bar.
///
/// Shared by the UIKit key deck, which calls it once per key, and the SwiftUI bar, which
/// reads the three slots and reports taps on them. Everything runs on the main thread in
/// touch-down order; the only work that leaves it is the QuickType bar, computed on a
/// serial queue and dropped when the text has moved on by the time it comes back.
///
/// Nothing typed is stored or logged here. The coordinator's shadow buffer is memory-only
/// and is wiped when the keyboard goes away.
@MainActor
public final class YapKeyboardTypingSession: ObservableObject {
    // MARK: Published to the bar

    @Published public private(set) var quickType = YapQuickTypeBarState.empty
    @Published public private(set) var policy: YapKeyboardPrivacyPolicy
    @Published public private(set) var field: YapKeyboardFieldContext
    /// The letter keys are showing, not the voice deck.
    @Published public var isDeckActive: Bool {
        didSet {
            guard isDeckActive != oldValue else { return }
            // The bar is only worked out while the letter keys are up.
            requestedGeneration = nil
            refreshQuickType()
        }
    }
    /// Height of the accessory bar the deck is laid out under.
    @Published public private(set) var barHeight: CGFloat = 42
    /// Width of the keyboard, from the deck's own bounds.
    @Published public private(set) var surfaceWidth: CGFloat = 0
    @Published public var settings: YapKeyboardRuntimeSettings {
        didSet {
            guard settings != oldValue else { return }
            applySettings()
        }
    }

    // MARK: Collaborators

    public let feedback: YapKeyboardFeedbackController
    public let bridge: any YapTextInputBridge
    public let coordinator: YapTypingSessionCoordinator
    private let checker: YapUITextCheckerAdapter

    /// The Mic key on the deck was tapped. The deck has already gone back to voice.
    public var onMicTap: (() -> Void)?
    /// A key changed the text. The host hides anything that belonged to the old text.
    public var onLocalEdit: (() -> Void)?

    /// The deck's hooks: a result to mirror, and a field or setting that changed the layout.
    var onResult: ((YapTypingResult, TimeInterval) -> Void)?
    var onFieldChange: ((_ documentChanged: Bool) -> Void)?
    var onHitboxContextChange: (() -> Void)?

    // MARK: QuickType plumbing

    private let quickTypeQueue = DispatchQueue(label: "app.yap.keyboard.quicktype", qos: .userInteractive)
    private let newestGeneration = YapGenerationBox()
    private var requestedGeneration: UInt64?
    private var displayedGeneration: UInt64?
    private var wordState = YapHitboxWordState.unknown
    private var lastDocumentID: String?
    private var retryScheduled = false

    public init(
        bridge: any YapTextInputBridge,
        settings: YapKeyboardRuntimeSettings = .default,
        field: YapKeyboardFieldContext = YapKeyboardFieldContext(),
        language: String = "en_US"
    ) {
        let checker = YapUITextCheckerAdapter()
        self.bridge = bridge
        self.checker = checker
        self.settings = settings
        self.field = field
        self.isDeckActive = settings.defaultToABC
        self.feedback = YapKeyboardFeedbackController(settings: settings)
        let traits = Self.effectiveTraits(field.traits, settings: settings)
        self.coordinator = YapTypingSessionCoordinator(
            bridge: bridge,
            spellChecker: checker,
            traits: traits,
            language: language,
            now: Self.now()
        )
        self.policy = coordinator.policy
        self.lastDocumentID = bridge.documentIdentifier
        coordinator.quickTypeMode = .deferred
        coordinator.isDoubleSpacePeriodEnabled = settings.doubleSpacePeriod
    }

    /// The clock every call here uses: seconds since boot, the same one `UITouch.timestamp`
    /// is on.
    public static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    // MARK: State the deck reads

    public var shiftState: YapShiftState { coordinator.shiftState }
    public var isReturnEnabled: Bool { coordinator.isReturnEnabled }

    /// What the hitbox engine may lean on for the next touch-down.
    public var hitboxContext: YapAdaptiveHitboxContext {
        let traits = coordinator.traits
        guard settings.adaptiveHitboxes, coordinator.policy.allowsAdaptiveLanguageScoring else {
            var context = YapAdaptiveHitboxContext.geometricOnly
            context.keyboardType = field.keyboardType
            return context
        }
        return YapAdaptiveHitboxContext(
            keyboardType: field.keyboardType,
            isSecure: traits.isSecureTextEntry,
            isStrictASCII: traits.keyboardKind.isStrictASCII,
            autocorrectionEnabled: traits.autocorrectionEnabled,
            previousCharacter: coordinator.effectiveContext.text.last,
            wordState: wordState
        )
    }

    /// The deck measured itself.
    func surfaceDidLayout(barHeight: CGFloat, width: CGFloat) {
        if self.barHeight != barHeight { self.barHeight = barHeight }
        if surfaceWidth != width { surfaceWidth = width }
    }

    // MARK: Keys

    @discardableResult
    func character(_ base: String, isShiftChord: Bool, now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleCharacter(base, now: now, isShiftChord: isShiftChord), now: now)
    }

    @discardableResult
    func space(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleSpace(now: now), now: now)
    }

    @discardableResult
    func returnKey(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleReturn(now: now), now: now)
    }

    @discardableResult
    func backspaceDown(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleBackspaceDown(now: now), now: now)
    }

    @discardableResult
    func backspaceRepeat(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleBackspaceRepeat(now: now), now: now)
    }

    @discardableResult
    func backspaceUp(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleBackspaceUp(now: now), now: now)
    }

    @discardableResult
    func shiftHoldBegan(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleShiftHoldBegan(now: now), now: now)
    }

    @discardableResult
    func shiftHoldEnded(now: TimeInterval) -> YapTypingResult {
        var result = coordinator.handleShiftHoldEnded(now: now)
        if !settings.enableCapsLock, result.shiftState == .capsLock {
            // With Caps Lock switched off a double tap is two single taps: on, then off.
            // The tap is dated well before now so a third quick tap starts again from one.
            result = coordinator.handleShiftTap(now: now - 10)
        }
        return finish(result, now: now)
    }

    @discardableResult
    func shiftHoldCancelled(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleShiftHoldCancelled(now: now), now: now)
    }

    @discardableResult
    func trackpadBegan(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleTrackpadBegan(now: now), now: now)
    }

    @discardableResult
    func trackpadMoved(deltaX: CGFloat, now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleTrackpadDelta(deltaX: Double(deltaX), now: now), now: now)
    }

    @discardableResult
    func trackpadEnded(now: TimeInterval) -> YapTypingResult {
        finish(coordinator.handleTrackpadEnded(now: now), now: now)
    }

    /// The Mic key: back to the voice deck, and start listening.
    func micTapped() {
        isDeckActive = false
        onMicTap?()
    }

    // MARK: Bar

    /// A QuickType slot was tapped. A bar that was computed for older text is ignored: its
    /// candidate belongs to a word that is no longer the one under the cursor.
    public func suggestionTapped(slot: Int) {
        guard displayedGeneration == coordinator.editGeneration else { return }
        feedback.barTap()
        let now = Self.now()
        finish(coordinator.handleSuggestionTap(slot: slot, now: now), now: now)
    }

    // MARK: Host

    /// The keyboard appeared, or the focused field changed. Starts a clean session.
    public func begin(field: YapKeyboardFieldContext) {
        update(field: field, forceNewDocument: true)
        feedback.prepare()
    }

    /// `textDidChange` or `selectionDidChange`. A different document starts a clean
    /// session; otherwise the host is compared with what the keyboard typed.
    public func hostDidChange(field: YapKeyboardFieldContext) {
        update(field: field, forceNewDocument: false)
    }

    /// Text went in, or the cursor moved, by a path that is not one of the keys: a
    /// dictation, a snippet, the voice deck's Delete. Nothing remembered about the last
    /// key still holds.
    public func noteExternalEdit() {
        let now = Self.now()
        finish(coordinator.handleCursorMoved(now: now), now: now, isLocalEdit: false)
    }

    /// Nothing was typed for a while: one more look at what the host shows.
    func idle(now: TimeInterval) {
        finish(coordinator.handleIdle(now: now), now: now, isLocalEdit: false)
    }

    /// The keyboard is going away. Everything typed is forgotten.
    public func end() {
        newestGeneration.invalidate()
        requestedGeneration = nil
        displayedGeneration = nil
        wordState = .unknown
        let result = coordinator.handleDisappear()
        checker.forget()
        if !quickType.isEmpty || quickType.isSuppressed { quickType = .empty }
        onResult?(result, Self.now())
    }

    /// Memory is short: forget what was typed and let the spell checker go.
    public func handleMemoryWarning() {
        end()
        checker.releaseChecker()
    }

    /// The user's keyboard preferences, as they are now. Called when the keyboard appears,
    /// when Yap says they changed, and by the sandbox as each switch is flipped.
    ///
    /// The settings take effect at once: the next key press clicks, corrects and offers
    /// alternates as they say. A changed "Default Deck" brings that deck up, and "Reset
    /// Keyboard Dictionary" has the keyboard forget what it learned while it was open.
    ///
    /// - Parameter previous: what was applied last; `nil` when this session was built from
    ///   `preferences` a moment ago.
    public func apply(_ preferences: YapKeyboardPreferences, replacing previous: YapKeyboardPreferences?) {
        let update = YapKeyboardPreferenceUpdate.resolve(from: previous, to: preferences)
        if settings != update.settings {
            settings = update.settings
        }
        if let showsLetters = update.switchesToABC, isDeckActive != showsLetters {
            isDeckActive = showsLetters
        }
        if update.forgetsLearning {
            forgetLearning()
        }
    }

    /// "Reset Keyboard Dictionary": everything the typing engine picked up while this
    /// keyboard was open goes, and it starts on the field as if it had just appeared.
    public func forgetLearning() {
        end()
        update(field: field, forceNewDocument: true)
    }

    public func updateSupplementaryLexicon(_ entries: [YapSupplementaryLexiconEntry]) {
        coordinator.updateSupplementaryLexicon(entries)
        requestedGeneration = nil
        refreshQuickType()
    }

    public func updateLearnedCorrections(_ corrections: [YapLearnedCorrection]) {
        coordinator.updateLearnedCorrections(corrections)
        requestedGeneration = nil
        refreshQuickType()
    }

    // MARK: Internals

    /// The field's traits with the user's settings laid over them. A setting only ever
    /// switches a behavior off.
    static func effectiveTraits(
        _ traits: YapTextFieldTraits,
        settings: YapKeyboardRuntimeSettings
    ) -> YapTextFieldTraits {
        var traits = traits
        if !settings.autoCorrection { traits.autocorrectionEnabled = false }
        if !settings.checkSpelling { traits.spellCheckingEnabled = false }
        if !settings.smartPunctuation {
            traits.smartQuotesEnabled = false
            traits.smartDashesEnabled = false
        }
        if !settings.autoCapitalization { traits.autocapitalizationKind = YapAutocapitalizationKind.none }
        return traits
    }

    private func applySettings() {
        feedback.settings = settings
        coordinator.isDoubleSpacePeriodEnabled = settings.doubleSpacePeriod
        let now = Self.now()
        let result = coordinator.handleTraitsChanged(
            Self.effectiveTraits(field.traits, settings: settings), now: now
        )
        onFieldChange?(false)
        requestedGeneration = nil
        finish(result, now: now, isLocalEdit: false)
    }

    private func update(field newField: YapKeyboardFieldContext, forceNewDocument: Bool) {
        let now = Self.now()
        let documentID = bridge.documentIdentifier
        let documentChanged = forceNewDocument || documentID != lastDocumentID
        lastDocumentID = documentID
        let fieldChanged = newField != field
        if fieldChanged { field = newField }

        let traits = Self.effectiveTraits(newField.traits, settings: settings)
        let result: YapTypingResult
        if documentChanged {
            result = coordinator.handleDocumentChanged(traits: traits, now: now)
        } else {
            if traits != coordinator.traits {
                coordinator.handleTraitsChanged(traits, now: now)
            }
            result = coordinator.handleHostCallback(now: now)
        }
        if fieldChanged || documentChanged {
            onFieldChange?(documentChanged)
        }
        finish(result, now: now, isLocalEdit: false)
    }

    /// Runs after every call into the coordinator: mirrors what changed, asks for a new
    /// bar, and tells the deck.
    @discardableResult
    private func finish(_ result: YapTypingResult, now: TimeInterval, isLocalEdit: Bool = true) -> YapTypingResult {
        if policy != coordinator.policy {
            policy = coordinator.policy
        }
        refreshQuickType()
        if isLocalEdit, result.events.contains(where: Self.changesText) {
            onLocalEdit?()
        }
        onResult?(result, now)
        if result.needsReconcileRetry {
            scheduleReconcileRetry()
        }
        return result
    }

    private static func changesText(_ event: YapTypingResult.Event) -> Bool {
        switch event {
        case .inserted, .autocorrected, .textReplacementExpanded, .suggestionAccepted, .curlyQuote,
             .smartDash, .doubleSpacePeriod, .autoSpaceEaten, .deleted, .undidReplacement,
             .undidAutoPeriod, .undidSmartDash:
            return true
        case .deferredBackspace, .backspaceStopped, .cursorMoved, .shiftChanged, .wiped, .ignored:
            return false
        }
    }

    /// The host is a callback behind: look again on the next turn of the run loop.
    private func scheduleReconcileRetry() {
        guard !retryScheduled else { return }
        retryScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            let now = Self.now()
            self.finish(self.coordinator.handleHostCallback(now: now), now: now, isLocalEdit: false)
        }
    }

    /// Asks the serial queue for the bar that goes with the text as it is now.
    ///
    /// The corrector is a value: the queue gets its own copy, and only the spell checker
    /// behind it is shared. A request for text that has since changed is skipped before it
    /// starts, and a result for it is refused when it comes back.
    private func refreshQuickType() {
        guard settings.predictiveBar, isDeckActive, let request = coordinator.quickTypeRequest else {
            newestGeneration.invalidate()
            requestedGeneration = nil
            displayedGeneration = nil
            let idle: YapQuickTypeBarState = coordinator.policy.allowsPredictions ? .empty : .suppressed
            if quickType != idle { quickType = idle }
            if wordState != .unknown {
                wordState = .unknown
                onHitboxContextChange?()
            }
            return
        }
        let generation = coordinator.editGeneration
        guard generation != requestedGeneration else { return }
        requestedGeneration = generation
        newestGeneration.set(generation)

        let job = YapQuickTypeJob(corrector: coordinator.corrector, request: request)
        let newest = newestGeneration
        quickTypeQueue.async { [weak self] in
            guard newest.isCurrent(generation) else { return }
            let state = job.corrector.barState(in: job.request)
            var word = YapHitboxWordState.unknown
            if let token = YapKeyboardCorrectorEngine.trailingToken(in: job.request.contextBefore) {
                word = job.corrector.isKnownWord(token.text) ? .completeValidWord : .incompletePrefix
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.publish(state, wordState: word, generation: generation)
                }
            }
        }
    }

    private func publish(_ state: YapQuickTypeBarState, wordState word: YapHitboxWordState, generation: UInt64) {
        guard coordinator.publishQuickType(state, forGeneration: generation) else { return }
        displayedGeneration = generation
        if quickType != state { quickType = state }
        if wordState != word {
            wordState = word
            onHitboxContextChange?()
        }
    }
}

/// One bar to work out, handed to the QuickType queue.
///
/// Safe to send across: the corrector is a value, so the queue has its own copy of every
/// table in it, and the one reference inside, the spell checker, lets a single caller in
/// at a time.
private struct YapQuickTypeJob: @unchecked Sendable {
    let corrector: YapKeyboardCorrectorEngine
    let request: YapCorrectorContext
}

/// The newest text generation a QuickType bar has been asked for, readable from the queue
/// that computes it.
private final class YapGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64?

    func set(_ generation: UInt64) {
        lock.lock()
        value = generation
        lock.unlock()
    }

    func invalidate() {
        lock.lock()
        value = nil
        lock.unlock()
    }

    func isCurrent(_ generation: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value == generation
    }
}

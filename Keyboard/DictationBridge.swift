import CoreFoundation
import Foundation
import Security
import UIKit

enum DictationURL {
    static let scheme = "monkeykeyboard"
    static let dictateHost = "dictate"

    static var startDictation: URL {
        URL(string: "\(scheme)://\(dictateHost)?source=keyboard")!
    }

    static func isDictationLaunch(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == dictateHost
    }
}

struct DictationRelayCommand: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case start
        case finish
        case cancel
        case shutdownRelay
    }

    let id: String
    let sessionID: String
    let kind: Kind
    let mode: DictationCleanupMode
    let beforeCursor: String?
    let afterCursor: String?
    let capitalizeSentence: Bool
    let timestamp: TimeInterval
}

struct DictationRelaySnapshot: Codable, Equatable, Sendable {
    enum Phase: String, Codable, Sendable {
        case idle
        case listening
        case cleaning
        case completed
        case failed
    }

    var sessionID: String
    var relayHeartbeat: TimeInterval
    var phase: Phase
    var finalizedText: String
    var volatileText: String
    var audioLevel: Float
    var cleanedText: String?
    var rawText: String?
    var usedLocalLLM: Bool
    var errorMessage: String?
    var updatedAt: TimeInterval
    var consumed: Bool

    var isRelayWarm: Bool {
        Date().timeIntervalSince1970 - relayHeartbeat < 3.5
    }

    var fullLiveText: String {
        SpeechTranscriptUpdate(
            finalizedText: finalizedText,
            volatileText: volatileText,
            audioLevel: audioLevel
        ).fullText
    }
}

/// Cross-process Keychain + Darwin notification bridge between MonkeyKeyboard.app and KeyboardExtension.appex.
/// Reuses the existing shared keychain-access-group entitlement so no extra provisioning capabilities are needed.
enum DictationSharedStore {
    static let commandNotification = "xyz.depollsoft.monkeykeyboard.dictation.command"
    static let stateNotification = "xyz.depollsoft.monkeykeyboard.dictation.state"

    private static let service = "xyz.depollsoft.monkeykeyboard.dictation"
    private static let commandAccount = "command"
    private static let stateAccount = "state"

    static func readCommand() -> DictationRelayCommand? {
        read(account: commandAccount)
    }

    static func writeCommand(_ command: DictationRelayCommand) {
        write(command, account: commandAccount)
        postDarwinNotification(commandNotification)
    }

    static func clearCommand(matchingID id: String? = nil) {
        if let id, let existing = readCommand(), existing.id != id {
            return
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: commandAccount
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func readSnapshot() -> DictationRelaySnapshot? {
        read(account: stateAccount)
    }

    static func writeSnapshot(_ snapshot: DictationRelaySnapshot, notify: Bool = true) {
        write(snapshot, account: stateAccount)
        if notify {
            postDarwinNotification(stateNotification)
        }
    }

    static func markSnapshotConsumed(sessionID: String) {
        guard var snapshot = readSnapshot(), snapshot.sessionID == sessionID, !snapshot.consumed else { return }
        snapshot.consumed = true
        snapshot.updatedAt = Date().timeIntervalSince1970
        write(snapshot, account: stateAccount)
    }

    private static func read<T: Decodable>(account: String) -> T? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func write<T: Encodable>(_ value: T, account: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    static func postDarwinNotification(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }
}

/// Thin Swift wrapper around CFNotificationCenterGetDarwinNotifyCenter for cross-process wakeups.
final class DarwinNotificationObserver: @unchecked Sendable {
    private let name: String
    private let callback: @MainActor @Sendable () -> Void

    init(name: String, callback: @escaping @MainActor @Sendable () -> Void) {
        self.name = name
        self.callback = callback
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            pointer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let callback = Unmanaged<DarwinNotificationObserver>.fromOpaque(observer).takeUnretainedValue().callback
                Task { @MainActor in
                    callback()
                }
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
    }

    deinit {
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            pointer,
            CFNotificationName(name as CFString),
            nil
        )
    }
}

/// Runs inside the companion app to capture audio and perform on-device speech recognition + LLM cleanup
/// for the keyboard extension, keeping the audio session warm briefly so follow-up dictations run inline.
@MainActor
@Observable
final class CompanionDictationRelay {
    static let shared = CompanionDictationRelay()

    enum Status: Equatable {
        case inactive
        case listening
        case cleaning
        case ready(cleaned: String, raw: String, usedLocalLLM: Bool)
        case armedWarm
        case error(String)
    }

    var status: Status = .inactive
    var finalizedText = ""
    var volatileText = ""
    var audioLevel: Float = 0
    var smartCleanup = KeyboardPreferences.load().smartDictation
    var showOverlay = false

    private let engine: SpeechCaptureEngine
    private let cleaner: DictationTextRefining
    private var commandObserver: DarwinNotificationObserver?
    private var heartbeatTask: Task<Void, Never>?
    private var idleShutdownTask: Task<Void, Never>?
    private var activeWorkTask: Task<Void, Never>?
    private var currentSessionID = ""
    private var currentContext = DictationCleanupContext()
    private var lastHandledCommandID = ""
    private var lastSnapshotPush: TimeInterval = 0

    /// Keep the audio relay armed for 2 minutes of idle time so back-to-back dictations in other apps
    /// require zero app switches, then release the mic automatically.
    private let warmIdleTimeout: Duration = .seconds(120)

    init(
        engine: SpeechCaptureEngine = OnDeviceSpeechEngine(),
        cleaner: DictationTextRefining = DictationCleaner.shared
    ) {
        self.engine = engine
        self.cleaner = cleaner
        self.engine.onUpdate = { [weak self] update in
            self?.handleEngineUpdate(update)
        }
        self.engine.onError = { [weak self] error in
            self?.handleEngineError(error)
        }
        commandObserver = DarwinNotificationObserver(name: DictationSharedStore.commandNotification) { [weak self] in
            self?.handleIncomingCommand()
        }
    }

    func launchFromKeyboardURL() {
        let prefs = KeyboardPreferences.load()
        smartCleanup = prefs.smartDictation
        showOverlay = true
        let sessionID = UUID().uuidString
        startRecording(sessionID: sessionID, mode: smartCleanup ? .smart : .verbatim, context: DictationCleanupContext())
    }

    func startRecording(sessionID: String, mode: DictationCleanupMode, context: DictationCleanupContext) {
        idleShutdownTask?.cancel()
        activeWorkTask?.cancel()
        currentSessionID = sessionID
        currentContext = context
        smartCleanup = (mode == .smart)
        finalizedText = ""
        volatileText = ""
        audioLevel = 0
        status = .listening

        if mode == .smart {
            cleaner.prewarm()
        }

        startHeartbeat()
        publishSnapshot(phase: .listening, notify: true)

        activeWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.engine.start(keepAudioSessionWarm: true)
            } catch is CancellationError {
                return
            } catch let error as SpeechCaptureError {
                guard self.currentSessionID == sessionID else { return }
                self.handleEngineError(error)
            } catch {
                guard self.currentSessionID == sessionID else { return }
                self.handleEngineError(.failed(error.localizedDescription))
            }
        }
    }

    func finishRecording(modeOverride: DictationCleanupMode? = nil, contextOverride: DictationCleanupContext? = nil) {
        guard status == .listening else { return }
        let mode = modeOverride ?? (smartCleanup ? .smart : .verbatim)
        let context = contextOverride ?? currentContext
        let sessionID = currentSessionID

        activeWorkTask?.cancel()
        status = .cleaning
        publishSnapshot(phase: .cleaning, notify: true)

        activeWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let raw = await self.engine.finish()
            guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
            let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedRaw.isEmpty {
                self.status = .armedWarm
                self.publishSnapshot(phase: .idle, notify: true)
                self.scheduleIdleShutdown()
                return
            }
            let result = await self.cleaner.clean(trimmedRaw, mode: mode, context: context)
            guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
            self.finalizedText = result.text
            self.volatileText = ""
            self.audioLevel = 0
            self.status = .ready(cleaned: result.text, raw: result.raw, usedLocalLLM: result.usedLocalLLM)
            self.publishSnapshot(
                phase: .completed,
                cleaned: result.text,
                raw: result.raw,
                usedLocalLLM: result.usedLocalLLM,
                notify: true
            )
            self.scheduleIdleShutdown()
        }
    }

    func cancelRecording() {
        activeWorkTask?.cancel()
        activeWorkTask = nil
        let cancelledID = currentSessionID
        currentSessionID = ""
        finalizedText = ""
        volatileText = ""
        audioLevel = 0
        status = .armedWarm
        publishSnapshot(sessionIDOverride: cancelledID, phase: .idle, notify: true)
        scheduleIdleShutdown()
        Task { @MainActor [weak self] in
            await self?.engine.cancel()
        }
    }

    func shutdownRelay() {
        idleShutdownTask?.cancel()
        activeWorkTask?.cancel()
        activeWorkTask = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
        showOverlay = false
        let closedID = currentSessionID
        currentSessionID = ""
        status = .inactive
        finalizedText = ""
        volatileText = ""
        audioLevel = 0
        DictationSharedStore.clearCommand()
        let closed = DictationRelaySnapshot(
            sessionID: closedID,
            relayHeartbeat: 0,
            phase: .idle,
            finalizedText: "",
            volatileText: "",
            audioLevel: 0,
            cleanedText: nil,
            rawText: nil,
            usedLocalLLM: false,
            errorMessage: nil,
            updatedAt: Date().timeIntervalSince1970,
            consumed: true
        )
        DictationSharedStore.writeSnapshot(closed, notify: true)
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.engine.cancel()
            self.engine.releaseWarmAudioSession()
        }
    }

    private func handleIncomingCommand() {
        guard let command = DictationSharedStore.readCommand(),
              command.id != lastHandledCommandID else { return }
        defer { DictationSharedStore.clearCommand(matchingID: command.id) }
        guard Date().timeIntervalSince1970 - command.timestamp < 10 else { return }
        lastHandledCommandID = command.id
        let context = DictationCleanupContext(
            beforeCursor: command.beforeCursor,
            afterCursor: command.afterCursor,
            capitalization: command.capitalizeSentence ? .sentences : .none
        )
        switch command.kind {
        case .start:
            startRecording(sessionID: command.sessionID, mode: command.mode, context: context)
        case .finish:
            if command.sessionID == currentSessionID || currentSessionID.isEmpty {
                finishRecording(modeOverride: command.mode, contextOverride: context)
            }
        case .cancel:
            if command.sessionID == currentSessionID {
                cancelRecording()
            }
        case .shutdownRelay:
            shutdownRelay()
        }
    }

    private func handleEngineUpdate(_ update: SpeechTranscriptUpdate) {
        guard status == .listening else { return }
        finalizedText = update.finalizedText
        volatileText = update.volatileText
        audioLevel = update.audioLevel

        let now = Date().timeIntervalSince1970
        if now - lastSnapshotPush >= 0.08 {
            lastSnapshotPush = now
            publishSnapshot(phase: .listening, notify: true)
        }
    }

    private func handleEngineError(_ error: SpeechCaptureError) {
        let failedSession = currentSessionID
        audioLevel = 0
        let message = error.localizedDescription
        status = .error(message)
        publishSnapshot(sessionIDOverride: failedSession, phase: .failed, errorMessage: message, notify: true)
        scheduleIdleShutdown()
        Task { @MainActor [weak self] in
            guard let self, self.currentSessionID == failedSession else { return }
            await self.engine.cancel()
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.2))
                guard !Task.isCancelled, let self else { break }
                if self.status == .inactive { break }
                self.refreshHeartbeat()
            }
        }
    }

    private func refreshHeartbeat() {
        let now = Date().timeIntervalSince1970
        if var existing = DictationSharedStore.readSnapshot(), existing.sessionID == currentSessionID {
            existing.relayHeartbeat = now
            DictationSharedStore.writeSnapshot(existing, notify: false)
        } else {
            publishSnapshot(phase: status == .listening ? .listening : .idle, notify: false)
        }
    }

    private func scheduleIdleShutdown() {
        idleShutdownTask?.cancel()
        idleShutdownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: self?.warmIdleTimeout ?? .seconds(120))
            guard !Task.isCancelled, let self else { return }
            if self.status != .listening && self.status != .cleaning {
                self.shutdownRelay()
            }
        }
    }

    private func publishSnapshot(
        sessionIDOverride: String? = nil,
        phase: DictationRelaySnapshot.Phase,
        cleaned: String? = nil,
        raw: String? = nil,
        usedLocalLLM: Bool = false,
        errorMessage: String? = nil,
        notify: Bool
    ) {
        let now = Date().timeIntervalSince1970
        let snapshot = DictationRelaySnapshot(
            sessionID: sessionIDOverride ?? currentSessionID,
            relayHeartbeat: now,
            phase: phase,
            finalizedText: finalizedText,
            volatileText: volatileText,
            audioLevel: audioLevel,
            cleanedText: cleaned,
            rawText: raw,
            usedLocalLLM: usedLocalLLM,
            errorMessage: errorMessage,
            updatedAt: now,
            consumed: false
        )
        DictationSharedStore.writeSnapshot(snapshot, notify: notify)
    }
}

/// Drives dictation inside KeyboardView, automatically choosing between:
/// 1) Direct on-device capture (companion app playground & test mode)
/// 2) Warm background relay from the companion app (zero-switch inline extension dictation)
/// 3) One-tap cold launch of the companion app voice relay when iOS blocks extension mic access
@MainActor
final class DictationController {
    enum ErrorAction: Equatable {
        case retry
        case openSettings
        case launchCompanionApp
    }

    enum State: Equatable {
        case idle
        case starting
        case listening(finalized: String, volatile: String, level: Float, viaRelay: Bool)
        case waitingForCompanionApp
        case cleaning(raw: String)
        case error(title: String, message: String, action: ErrorAction)
    }

    struct Delivery: Equatable {
        let insertedText: String
        let rawInsertion: String
        let usedSmartCleanup: Bool
        let usedLocalLLM: Bool
    }

    var onStateChange: ((State) -> Void)?
    var onDeliver: ((Delivery) -> Void)?

    private(set) var state: State = .idle {
        didSet {
            if state != oldValue {
                onStateChange?(state)
            }
        }
    }

    private let engine: SpeechCaptureEngine
    private let cleaner: DictationTextRefining
    private var stateObserver: DarwinNotificationObserver?
    private var pollTask: Task<Void, Never>?
    private var activeSessionID = ""
    private var usingRelay = false
    private var smartCleanup = true
    private var activeContext = DictationCleanupContext()
    private var testTranscript: String?

    init(
        engine: SpeechCaptureEngine = OnDeviceSpeechEngine(),
        cleaner: DictationTextRefining = DictationCleaner.shared
    ) {
        self.engine = engine
        self.cleaner = cleaner
        self.engine.onUpdate = { [weak self] update in
            guard let self, !self.usingRelay else { return }
            if case .listening = self.state {
                self.state = .listening(
                    finalized: update.finalizedText,
                    volatile: update.volatileText,
                    level: update.audioLevel,
                    viaRelay: false
                )
            } else if case .starting = self.state {
                self.state = .listening(
                    finalized: update.finalizedText,
                    volatile: update.volatileText,
                    level: update.audioLevel,
                    viaRelay: false
                )
            }
        }
        self.engine.onError = { [weak self] error in
            guard let self, !self.usingRelay else { return }
            self.handleLocalError(error)
        }
    }

    var supportsLocalLLM: Bool { cleaner.supportsLocalLLM }

    func setSmartCleanup(_ enabled: Bool) {
        smartCleanup = enabled
    }

    /// Checks whether the companion app has a freshly finished transcript or an active live session
    /// waiting for the keyboard extension when the user returns to their host app.
    func syncWithRelay(context: DictationCleanupContext, smartCleanup: Bool) -> Bool {
        guard let snapshot = DictationSharedStore.readSnapshot() else { return false }
        let age = Date().timeIntervalSince1970 - snapshot.updatedAt
        guard age < 90 else { return false }

        if snapshot.phase == .completed, !snapshot.consumed,
           let cleaned = snapshot.cleanedText, !cleaned.isEmpty {
            DictationSharedStore.markSnapshotConsumed(sessionID: snapshot.sessionID)
            let formattedCleaned = DictationInsertionFormatter.format(cleaned, context: context)
            let formattedRaw = DictationInsertionFormatter.format(snapshot.rawText ?? cleaned, context: context)
            state = .idle
            stopRelayObservation()
            onDeliver?(Delivery(
                insertedText: formattedCleaned,
                rawInsertion: formattedRaw,
                usedSmartCleanup: smartCleanup && formattedCleaned != formattedRaw,
                usedLocalLLM: snapshot.usedLocalLLM
            ))
            return true
        }

        if snapshot.phase == .listening, snapshot.isRelayWarm {
            self.usingRelay = true
            self.activeSessionID = snapshot.sessionID
            self.activeContext = context
            self.smartCleanup = smartCleanup
            beginRelayObservation()
            state = .listening(
                finalized: snapshot.finalizedText,
                volatile: snapshot.volatileText,
                level: snapshot.audioLevel,
                viaRelay: true
            )
            return true
        }

        return false
    }

    func start(
        isPreview: Bool,
        hasFullAccess: Bool,
        smartCleanup: Bool,
        context: DictationCleanupContext,
        openCompanionApp: () -> Bool
    ) {
        self.smartCleanup = smartCleanup
        self.activeContext = context
        stopRelayObservation()

        // Deterministic test hook for automated UI tests.
        if let simulated = ProcessInfo.processInfo.environment["MONKEY_DICTATION_TEST_TRANSCRIPT"], !simulated.isEmpty {
            testTranscript = simulated
            usingRelay = false
            state = .listening(finalized: "", volatile: simulated, level: 0.45, viaRelay: false)
            return
        }
        testTranscript = nil

        if isPreview {
            startDirectCapture()
            return
        }

        guard hasFullAccess else {
            state = .error(
                title: "Turn on Full Access",
                message: "On-device dictation uses Monkey Keyboard’s private voice relay. Enable Allow Full Access in iOS Settings → Keyboards → Monkey Keyboard.",
                action: .openSettings
            )
            return
        }

        // If the companion app already finished a transcript, insert it immediately.
        if syncWithRelay(context: context, smartCleanup: smartCleanup) {
            return
        }

        // If the companion app audio relay is already warm in the background, start inline with zero switch!
        if let snapshot = DictationSharedStore.readSnapshot(), snapshot.isRelayWarm {
            startViaWarmRelay(context: context)
            return
        }

        // Otherwise, open Monkey Keyboard to arm the background voice relay.
        usingRelay = true
        activeSessionID = UUID().uuidString
        beginRelayObservation()
        if openCompanionApp() {
            state = .waitingForCompanionApp
        } else {
            state = .error(
                title: "Start Voice Relay",
                message: "Open Monkey Keyboard once to activate on-device dictation, then return here to speak directly in any app.",
                action: .launchCompanionApp
            )
        }
    }

    func finish() {
        if let simulated = testTranscript {
            testTranscript = nil
            finalizeLocalTranscript(simulated)
            return
        }

        if usingRelay {
            guard !activeSessionID.isEmpty else {
                state = .idle
                return
            }
            let rawPreview: String
            if case let .listening(finalized, volatile, _, _) = state {
                rawPreview = SpeechTranscriptUpdate(finalizedText: finalized, volatileText: volatile, audioLevel: 0).fullText
            } else {
                rawPreview = ""
            }
            state = .cleaning(raw: rawPreview)
            let command = DictationRelayCommand(
                id: UUID().uuidString,
                sessionID: activeSessionID,
                kind: .finish,
                mode: smartCleanup ? .smart : .verbatim,
                beforeCursor: activeContext.beforeCursor,
                afterCursor: activeContext.afterCursor,
                capitalizeSentence: activeContext.capitalization != .none,
                timestamp: Date().timeIntervalSince1970
            )
            DictationSharedStore.writeCommand(command)
            return
        }

        let currentText: String
        if case let .listening(finalized, volatile, _, _) = state {
            currentText = SpeechTranscriptUpdate(finalizedText: finalized, volatileText: volatile, audioLevel: 0).fullText
        } else {
            currentText = ""
        }
        state = .cleaning(raw: currentText)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let raw = await self.engine.finish()
            self.finalizeLocalTranscript(raw)
        }
    }

    func cancel() {
        testTranscript = nil
        if usingRelay {
            if !activeSessionID.isEmpty {
                let command = DictationRelayCommand(
                    id: UUID().uuidString,
                    sessionID: activeSessionID,
                    kind: .cancel,
                    mode: smartCleanup ? .smart : .verbatim,
                    beforeCursor: nil,
                    afterCursor: nil,
                    capitalizeSentence: true,
                    timestamp: Date().timeIntervalSince1970
                )
                DictationSharedStore.writeCommand(command)
            }
            stopRelayObservation()
            usingRelay = false
            activeSessionID = ""
            state = .idle
            return
        }
        state = .idle
        Task { @MainActor [weak self] in
            await self?.engine.cancel()
        }
    }

    private func startDirectCapture() {
        usingRelay = false
        state = .starting
        if smartCleanup {
            cleaner.prewarm()
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.engine.start(keepAudioSessionWarm: false)
                if case .starting = self.state {
                    self.state = .listening(finalized: "", volatile: "", level: 0, viaRelay: false)
                }
            } catch let error as SpeechCaptureError {
                self.handleLocalError(error)
            } catch {
                self.handleLocalError(.failed(error.localizedDescription))
            }
        }
    }

    private func finalizeLocalTranscript(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            state = .idle
            return
        }
        let mode: DictationCleanupMode = smartCleanup ? .smart : .verbatim
        let context = activeContext
        state = .cleaning(raw: trimmed)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.cleaner.clean(trimmed, mode: mode, context: context)
            let formattedText = DictationInsertionFormatter.format(result.text, context: context)
            let formattedRaw = DictationInsertionFormatter.format(
                RuleBasedDictationCleaner.cleanVerbatim(result.raw, sentenceStart: context.isSentenceStart),
                context: context
            )
            self.state = .idle
            guard !formattedText.isEmpty else { return }
            self.onDeliver?(Delivery(
                insertedText: formattedText,
                rawInsertion: formattedRaw,
                usedSmartCleanup: mode == .smart && formattedText != formattedRaw,
                usedLocalLLM: result.usedLocalLLM
            ))
        }
    }

    private func startViaWarmRelay(context: DictationCleanupContext) {
        usingRelay = true
        let sessionID = UUID().uuidString
        activeSessionID = sessionID
        state = .listening(finalized: "", volatile: "", level: 0, viaRelay: true)
        beginRelayObservation()

        let command = DictationRelayCommand(
            id: UUID().uuidString,
            sessionID: sessionID,
            kind: .start,
            mode: smartCleanup ? .smart : .verbatim,
            beforeCursor: context.beforeCursor,
            afterCursor: context.afterCursor,
            capitalizeSentence: context.capitalization != .none,
            timestamp: Date().timeIntervalSince1970
        )
        DictationSharedStore.writeCommand(command)
    }

    private func beginRelayObservation() {
        stopRelayObservation()
        stateObserver = DarwinNotificationObserver(name: DictationSharedStore.stateNotification) { [weak self] in
            self?.applyLatestRelaySnapshot()
        }
        // Lightweight fallback poll while actively dictating over relay in case a Darwin wakeup coalesced.
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(160))
                guard !Task.isCancelled, let self, self.usingRelay else { break }
                self.applyLatestRelaySnapshot()
            }
        }
    }

    private func stopRelayObservation() {
        stateObserver = nil
        pollTask?.cancel()
        pollTask = nil
    }

    private func applyLatestRelaySnapshot() {
        guard usingRelay, let snapshot = DictationSharedStore.readSnapshot() else { return }
        if !activeSessionID.isEmpty && snapshot.sessionID != activeSessionID {
            // If we cold-launched the companion app, adopt its newly created session ID automatically.
            if case .waitingForCompanionApp = state, snapshot.phase == .listening || snapshot.phase == .completed {
                activeSessionID = snapshot.sessionID
            } else {
                return
            }
        }

        switch snapshot.phase {
        case .listening:
            state = .listening(
                finalized: snapshot.finalizedText,
                volatile: snapshot.volatileText,
                level: snapshot.audioLevel,
                viaRelay: true
            )
        case .cleaning:
            state = .cleaning(raw: snapshot.fullLiveText)
        case .completed:
            guard !snapshot.consumed else { return }
            DictationSharedStore.markSnapshotConsumed(sessionID: snapshot.sessionID)
            stopRelayObservation()
            usingRelay = false
            activeSessionID = ""
            state = .idle
            guard let cleaned = snapshot.cleanedText, !cleaned.isEmpty else { return }
            let formattedText = DictationInsertionFormatter.format(cleaned, context: activeContext)
            let formattedRaw = DictationInsertionFormatter.format(
                RuleBasedDictationCleaner.cleanVerbatim(
                    snapshot.rawText ?? cleaned,
                    sentenceStart: activeContext.isSentenceStart
                ),
                context: activeContext
            )
            onDeliver?(Delivery(
                insertedText: formattedText,
                rawInsertion: formattedRaw,
                usedSmartCleanup: smartCleanup && formattedText != formattedRaw,
                usedLocalLLM: snapshot.usedLocalLLM
            ))
        case .failed:
            stopRelayObservation()
            usingRelay = false
            state = .error(
                title: "Dictation unavailable",
                message: snapshot.errorMessage ?? "Could not start on-device dictation.",
                action: .retry
            )
        case .idle:
            switch state {
            case .cleaning, .listening, .waitingForCompanionApp:
                if snapshot.relayHeartbeat == 0 || snapshot.sessionID == activeSessionID {
                    stopRelayObservation()
                    usingRelay = false
                    activeSessionID = ""
                    state = .idle
                }
            default:
                break
            }
        }
    }

    private func handleLocalError(_ error: SpeechCaptureError) {
        Task { @MainActor [weak self] in
            await self?.engine.cancel()
        }
        switch error {
        case .microphonePermissionDenied:
            state = .error(
                title: "Allow Microphone",
                message: error.localizedDescription,
                action: .openSettings
            )
        case .speechPermissionDenied:
            state = .error(
                title: "Allow Speech Recognition",
                message: error.localizedDescription,
                action: .openSettings
            )
        case .recognizerUnavailable:
            state = .error(
                title: "Speech model unavailable",
                message: error.localizedDescription,
                action: .retry
            )
        case .audioCaptureRestricted:
            state = .error(
                title: "Open Monkey Keyboard",
                message: "Open Monkey Keyboard once to activate the private background voice relay.",
                action: .launchCompanionApp
            )
        case .failed(let message):
            state = .error(
                title: "Dictation stopped",
                message: message,
                action: .retry
            )
        }
    }
}

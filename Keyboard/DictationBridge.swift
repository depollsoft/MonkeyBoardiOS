import CoreFoundation
import Foundation
import Security
import UIKit

enum DictationURL {
    static let scheme = "monkeykeyboard"
    static let dictateHost = "dictate"

    static func startDictation(sessionID: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = dictateHost
        var items = [URLQueryItem(name: "source", value: "keyboard")]
        if let sessionID, !sessionID.isEmpty {
            items.append(URLQueryItem(name: "session", value: sessionID))
        }
        components.queryItems = items
        return components.url!
    }

    static func isDictationLaunch(_ url: URL) -> Bool {
        url.scheme?.lowercased() == scheme && url.host?.lowercased() == dictateHost
    }

    static func sessionID(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let value = components.queryItems?.first(where: { $0.name == "session" })?.value,
              !value.isEmpty else { return nil }
        return value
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

struct DictationRelayHeartbeat: Codable, Equatable, Sendable {
    let timestamp: TimeInterval
    let activeSessionID: String

    var isFresh: Bool {
        Date().timeIntervalSince1970 - timestamp < 3.5
    }
}

struct DictationRelayAck: Codable, Equatable, Sendable {
    let sessionID: String
    let consumedAt: TimeInterval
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
/// Uses separate Keychain accounts for command, snapshot, heartbeat, and consumption ack so concurrent writes
/// never clobber one another or restore scrubbed transcripts.
enum DictationSharedStore {
    static let commandNotification = "xyz.depollsoft.monkeykeyboard.dictation.command"
    static let stateNotification = "xyz.depollsoft.monkeykeyboard.dictation.state"

    private static let service = "xyz.depollsoft.monkeykeyboard.dictation"
    private static let commandAccount = "command"
    private static let stateAccount = "state"
    private static let heartbeatAccount = "heartbeat"
    private static let ackAccount = "ack"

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
        delete(account: commandAccount)
    }

    static func readHeartbeat() -> DictationRelayHeartbeat? {
        read(account: heartbeatAccount)
    }

    static func writeHeartbeat(activeSessionID: String, timestamp: TimeInterval = Date().timeIntervalSince1970) {
        write(DictationRelayHeartbeat(timestamp: timestamp, activeSessionID: activeSessionID), account: heartbeatAccount)
    }

    static func clearHeartbeat() {
        delete(account: heartbeatAccount)
    }

    static var isRelayAlive: Bool {
        readHeartbeat()?.isFresh == true
    }

    static func readAck() -> DictationRelayAck? {
        read(account: ackAccount)
    }

    static func isSessionConsumed(_ sessionID: String) -> Bool {
        guard !sessionID.isEmpty else { return false }
        return readAck()?.sessionID == sessionID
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

    /// Records a separate consumption acknowledgement and immediately scrubs transcript text from Keychain.
    static func markSnapshotConsumed(sessionID: String) {
        guard !sessionID.isEmpty else { return }
        let now = Date().timeIntervalSince1970
        write(DictationRelayAck(sessionID: sessionID, consumedAt: now), account: ackAccount)
        if var snapshot = readSnapshot(), snapshot.sessionID == sessionID {
            snapshot.consumed = true
            snapshot.cleanedText = nil
            snapshot.rawText = nil
            snapshot.finalizedText = ""
            snapshot.volatileText = ""
            snapshot.updatedAt = now
            write(snapshot, account: stateAccount)
        }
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

    private static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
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
/// for the keyboard extension while actively recording.
@MainActor
@Observable
final class CompanionDictationRelay {
    static let shared = CompanionDictationRelay()

    enum Status: Equatable {
        case inactive
        case listening
        case cleaning
        case ready(cleaned: String, raw: String, usedLocalLLM: Bool)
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
    private var activeWorkTask: Task<Void, Never>?
    private var currentSessionID = ""
    private var currentContext = DictationCleanupContext()
    private var lastHandledCommandID = ""
    private var lastSnapshotPush: TimeInterval = 0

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

    func launchFromKeyboardURL(_ url: URL? = nil) {
        let prefs = KeyboardPreferences.load()
        smartCleanup = prefs.smartDictation
        showOverlay = true
        if let url {
            // Only auto-start recording for URL launches authenticated by a fresh pending start
            // command written by our keyboard extension in the shared Keychain.
            guard let urlSession = DictationURL.sessionID(from: url),
                  let pending = DictationSharedStore.readCommand(),
                  pending.kind == .start,
                  pending.sessionID == urlSession,
                  Date().timeIntervalSince1970 - pending.timestamp < 15 else {
                return
            }
            DictationSharedStore.clearCommand(matchingID: pending.id)
            lastHandledCommandID = pending.id
            let context = DictationCleanupContext(
                beforeCursor: pending.beforeCursor,
                afterCursor: pending.afterCursor,
                capitalization: pending.capitalizeSentence ? .sentences : .none
            )
            startRecording(sessionID: urlSession, mode: pending.mode, context: context)
            return
        }
        let sessionID = UUID().uuidString
        startRecording(sessionID: sessionID, mode: smartCleanup ? .smart : .verbatim, context: DictationCleanupContext())
    }

    func startRecording(sessionID: String, mode: DictationCleanupMode, context: DictationCleanupContext) {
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
                try await self.engine.start(keepAudioSessionWarm: false)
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
                self.stopHeartbeat()
                self.status = .inactive
                self.publishSnapshot(sessionIDOverride: sessionID, phase: .idle, heartbeat: 0, notify: true)
                return
            }
            let result = await self.cleaner.clean(trimmedRaw, mode: mode, context: context)
            guard !Task.isCancelled, self.currentSessionID == sessionID else { return }
            self.finalizedText = result.text
            self.volatileText = ""
            self.audioLevel = 0
            self.status = .ready(cleaned: result.text, raw: result.raw, usedLocalLLM: result.usedLocalLLM)
            self.stopHeartbeat()
            self.publishSnapshot(
                sessionIDOverride: sessionID,
                phase: .completed,
                heartbeat: 0,
                cleaned: result.text,
                raw: result.raw,
                usedLocalLLM: result.usedLocalLLM,
                notify: true
            )
        }
    }

    func cancelRecording() {
        activeWorkTask?.cancel()
        activeWorkTask = nil
        stopHeartbeat()
        let cancelledID = currentSessionID
        currentSessionID = ""
        finalizedText = ""
        volatileText = ""
        audioLevel = 0
        status = .inactive
        publishSnapshot(sessionIDOverride: cancelledID, phase: .idle, heartbeat: 0, notify: true)
        Task { @MainActor [weak self] in
            await self?.engine.cancel()
        }
    }

    func shutdownRelay() {
        activeWorkTask?.cancel()
        activeWorkTask = nil
        stopHeartbeat()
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
        stopHeartbeat()
        finalizedText = ""
        volatileText = ""
        audioLevel = 0
        let message = error.localizedDescription
        status = .error(message)
        publishSnapshot(sessionIDOverride: failedSession, phase: .failed, heartbeat: 0, errorMessage: message, notify: true)
        Task { @MainActor [weak self] in
            guard let self, self.currentSessionID == failedSession else { return }
            await self.engine.cancel()
        }
    }

    private func startHeartbeat() {
        heartbeatTask?.cancel()
        DictationSharedStore.writeHeartbeat(activeSessionID: currentSessionID)
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.0))
                guard !Task.isCancelled, let self else { break }
                guard self.status == .listening || self.status == .cleaning else { break }
                // Writes only to the dedicated heartbeat key, never touching snapshot or ack state.
                DictationSharedStore.writeHeartbeat(activeSessionID: self.currentSessionID)
            }
        }
    }

    private func stopHeartbeat() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        DictationSharedStore.clearHeartbeat()
    }

    private func publishSnapshot(
        sessionIDOverride: String? = nil,
        phase: DictationRelaySnapshot.Phase,
        heartbeat: TimeInterval? = nil,
        cleaned: String? = nil,
        raw: String? = nil,
        usedLocalLLM: Bool = false,
        errorMessage: String? = nil,
        notify: Bool
    ) {
        let now = Date().timeIntervalSince1970
        let snapshot = DictationRelaySnapshot(
            sessionID: sessionIDOverride ?? currentSessionID,
            relayHeartbeat: heartbeat ?? now,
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
/// 2) Active companion-app voice relay (inline streaming & cleanup for keyboard extensions)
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
        let cleanedText: String
        let rawText: String
        let usedSmartCleanup: Bool
        let usedLocalLLM: Bool

        /// Formats cleaned and raw text against the live cursor context right at insertion time.
        @MainActor
        func formatted(for context: DictationCleanupContext) -> (inserted: String, raw: String) {
            let formattedCleaned = DictationInsertionFormatter.format(cleanedText, context: context)
            let formattedRaw = DictationInsertionFormatter.format(
                RuleBasedDictationCleaner.cleanVerbatim(rawText, sentenceStart: context.isSentenceStart),
                context: context
            )
            return (formattedCleaned, formattedRaw)
        }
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

    var hasActiveRelaySession: Bool {
        guard usingRelay else { return false }
        switch state {
        case .starting, .listening, .waitingForCompanionApp, .cleaning:
            return true
        case .idle, .error:
            return false
        }
    }

    private let engine: SpeechCaptureEngine
    private let cleaner: DictationTextRefining
    private var stateObserver: DarwinNotificationObserver?
    private var pollTask: Task<Void, Never>?
    private var localWorkTask: Task<Void, Never>?
    private var localGeneration: UInt64 = 0
    private var activeSessionID = ""
    private var relayStartedAt: TimeInterval = 0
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

    /// Synchronizes with an active or freshly completed relay session belonging to this keyboard instance.
    /// Pass `allowUnattachedCompletion: true` only on an explicit microphone tap so unrelated text fields
    /// never silently receive text dictated in the companion app.
    func syncWithRelay(
        context: DictationCleanupContext,
        smartCleanup: Bool,
        allowUnattachedCompletion: Bool = false
    ) -> Bool {
        guard let snapshot = DictationSharedStore.readSnapshot() else { return false }
        let age = Date().timeIntervalSince1970 - snapshot.updatedAt
        guard age < 90 else { return false }

        let isAlreadyConsumed = snapshot.consumed || DictationSharedStore.isSessionConsumed(snapshot.sessionID)
        let matchesOurSession = !activeSessionID.isEmpty && snapshot.sessionID == activeSessionID

        if snapshot.phase == .completed, !isAlreadyConsumed,
           matchesOurSession || allowUnattachedCompletion,
           let cleaned = snapshot.cleanedText, !cleaned.isEmpty {
            DictationSharedStore.markSnapshotConsumed(sessionID: snapshot.sessionID)
            stopRelayObservation()
            usingRelay = false
            activeSessionID = ""
            state = .idle
            deliverTranscript(cleaned: cleaned, raw: snapshot.rawText ?? cleaned, usedLocalLLM: snapshot.usedLocalLLM, context: context, smartCleanup: smartCleanup)
            return true
        }

        let relayAlive = DictationSharedStore.isRelayAlive || snapshot.isRelayWarm
        if relayAlive, matchesOurSession || allowUnattachedCompletion,
           snapshot.phase == .listening || snapshot.phase == .cleaning {
            self.usingRelay = true
            self.activeSessionID = snapshot.sessionID
            self.activeContext = context
            self.smartCleanup = smartCleanup
            self.relayStartedAt = Date().timeIntervalSince1970
            beginRelayObservation()
            if snapshot.phase == .listening {
                state = .listening(
                    finalized: snapshot.finalizedText,
                    volatile: snapshot.volatileText,
                    level: snapshot.audioLevel,
                    viaRelay: true
                )
            } else {
                state = .cleaning(raw: snapshot.fullLiveText)
            }
            return true
        }

        return false
    }

    func start(
        isPreview: Bool,
        hasFullAccess: Bool,
        smartCleanup: Bool,
        context: DictationCleanupContext,
        openCompanionApp: (URL) -> Bool
    ) {
        localGeneration &+= 1
        localWorkTask?.cancel()
        localWorkTask = nil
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

        // On an explicit mic tap, deliver any unconsumed transcript or attach to an active relay session.
        if syncWithRelay(context: context, smartCleanup: smartCleanup, allowUnattachedCompletion: true) {
            return
        }

        // If the companion app relay is actively heartbeating, start inline without switching apps.
        if DictationSharedStore.isRelayAlive {
            startViaWarmRelay(context: context)
            return
        }

        // Otherwise, write an authenticated start command in the shared Keychain and launch Monkey Keyboard.
        usingRelay = true
        let sessionID = UUID().uuidString
        activeSessionID = sessionID
        relayStartedAt = Date().timeIntervalSince1970
        let startCommand = DictationRelayCommand(
            id: UUID().uuidString,
            sessionID: sessionID,
            kind: .start,
            mode: smartCleanup ? .smart : .verbatim,
            beforeCursor: context.beforeCursor,
            afterCursor: context.afterCursor,
            capitalizeSentence: context.capitalization != .none,
            timestamp: relayStartedAt
        )
        DictationSharedStore.writeCommand(startCommand)
        beginRelayObservation()
        let launchURL = DictationURL.startDictation(sessionID: sessionID)
        if openCompanionApp(launchURL) {
            state = .waitingForCompanionApp
        } else {
            DictationSharedStore.clearCommand(matchingID: startCommand.id)
            stopRelayObservation()
            usingRelay = false
            activeSessionID = ""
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
            finalizeLocalTranscript(simulated, generation: localGeneration)
            return
        }

        if usingRelay {
            guard !activeSessionID.isEmpty, case .listening = state else {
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

        let generation = localGeneration
        let currentText: String
        if case let .listening(finalized, volatile, _, _) = state {
            currentText = SpeechTranscriptUpdate(finalizedText: finalized, volatileText: volatile, audioLevel: 0).fullText
        } else {
            currentText = ""
        }
        state = .cleaning(raw: currentText)

        localWorkTask?.cancel()
        localWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let raw = await self.engine.finish()
            guard !Task.isCancelled, self.localGeneration == generation else { return }
            self.finalizeLocalTranscript(raw, generation: generation)
        }
    }

    func cancel() {
        localGeneration &+= 1
        localWorkTask?.cancel()
        localWorkTask = nil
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
        let generation = localGeneration
        state = .starting
        if smartCleanup {
            cleaner.prewarm()
        }
        localWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.engine.start(keepAudioSessionWarm: false)
                guard !Task.isCancelled, self.localGeneration == generation else {
                    return
                }
                if case .starting = self.state {
                    self.state = .listening(finalized: "", volatile: "", level: 0, viaRelay: false)
                }
            } catch is CancellationError {
                return
            } catch let error as SpeechCaptureError {
                guard self.localGeneration == generation else { return }
                self.handleLocalError(error)
            } catch {
                guard self.localGeneration == generation else { return }
                self.handleLocalError(.failed(error.localizedDescription))
            }
        }
    }

    private func finalizeLocalTranscript(_ raw: String, generation: UInt64) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            if localGeneration == generation {
                state = .idle
            }
            return
        }
        let mode: DictationCleanupMode = smartCleanup ? .smart : .verbatim
        let context = activeContext
        state = .cleaning(raw: trimmed)

        localWorkTask?.cancel()
        localWorkTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.cleaner.clean(trimmed, mode: mode, context: context)
            guard !Task.isCancelled, self.localGeneration == generation else { return }
            self.state = .idle
            self.deliverTranscript(
                cleaned: result.text,
                raw: result.raw,
                usedLocalLLM: result.usedLocalLLM,
                context: context,
                smartCleanup: mode == .smart
            )
        }
    }

    private func deliverTranscript(
        cleaned: String,
        raw: String,
        usedLocalLLM: Bool,
        context: DictationCleanupContext,
        smartCleanup: Bool
    ) {
        let trimmedCleaned = cleaned.trimmingCharacters(in: .whitespaces)
        guard !trimmedCleaned.isEmpty else { return }
        onDeliver?(Delivery(
            cleanedText: trimmedCleaned,
            rawText: raw,
            usedSmartCleanup: smartCleanup,
            usedLocalLLM: usedLocalLLM
        ))
    }

    private func startViaWarmRelay(context: DictationCleanupContext) {
        usingRelay = true
        let sessionID = UUID().uuidString
        activeSessionID = sessionID
        relayStartedAt = Date().timeIntervalSince1970
        // Stay in `.starting` until the companion acknowledges with a matching `.listening` snapshot.
        state = .starting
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
        guard usingRelay else { return }
        let now = Date().timeIntervalSince1970
        let snapshot = DictationSharedStore.readSnapshot()
        let relayAlive = DictationSharedStore.isRelayAlive || (snapshot?.isRelayWarm == true)

        if let snapshot {
            let matchesSession = !activeSessionID.isEmpty && snapshot.sessionID == activeSessionID
            let isFreshForColdLaunch = snapshot.updatedAt >= relayStartedAt - 1.0
            let canAdoptColdLaunch = (state == .waitingForCompanionApp) && isFreshForColdLaunch
                && [.listening, .cleaning, .completed, .failed].contains(snapshot.phase)

            if matchesSession || canAdoptColdLaunch {
                if !matchesSession {
                    activeSessionID = snapshot.sessionID
                }
                // Handle terminal snapshots FIRST so heartbeat clearing on finish/error never masks delivery.
                switch snapshot.phase {
                case .completed:
                    let alreadyConsumed = snapshot.consumed || DictationSharedStore.isSessionConsumed(snapshot.sessionID)
                    guard !alreadyConsumed else { return }
                    DictationSharedStore.markSnapshotConsumed(sessionID: snapshot.sessionID)
                    stopRelayObservation()
                    usingRelay = false
                    activeSessionID = ""
                    state = .idle
                    guard let cleaned = snapshot.cleanedText, !cleaned.isEmpty else { return }
                    deliverTranscript(
                        cleaned: cleaned,
                        raw: snapshot.rawText ?? cleaned,
                        usedLocalLLM: snapshot.usedLocalLLM,
                        context: activeContext,
                        smartCleanup: smartCleanup
                    )
                    return
                case .failed:
                    stopRelayObservation()
                    usingRelay = false
                    activeSessionID = ""
                    state = .error(
                        title: "Dictation unavailable",
                        message: snapshot.errorMessage ?? "Could not start on-device dictation.",
                        action: .launchCompanionApp
                    )
                    return
                case .idle:
                    switch state {
                    case .cleaning, .listening, .waitingForCompanionApp, .starting:
                        if snapshot.relayHeartbeat == 0 || matchesSession {
                            stopRelayObservation()
                            usingRelay = false
                            activeSessionID = ""
                            state = .idle
                        }
                    default:
                        break
                    }
                    return
                case .cleaning:
                    state = .cleaning(raw: snapshot.fullLiveText)
                    return
                case .listening:
                    // Do not let an older listening snapshot overwrite a user-initiated `.cleaning` state.
                    if case .cleaning = state { return }
                    if relayAlive {
                        state = .listening(
                            finalized: snapshot.finalizedText,
                            volatile: snapshot.volatileText,
                            level: snapshot.audioLevel,
                            viaRelay: true
                        )
                        return
                    }
                }
            }
        }

        // Detect stalled start, failed companion launch, or suspended relay when no terminal snapshot arrived.
        if case .starting = state, now - relayStartedAt > 3.5 {
            failDisconnectedRelay()
        } else if case .waitingForCompanionApp = state, now - relayStartedAt > 12.0 {
            failDisconnectedRelay()
        } else if case .listening = state, !relayAlive {
            failDisconnectedRelay()
        }
    }

    private func failDisconnectedRelay() {
        let abandonedSession = activeSessionID
        if !abandonedSession.isEmpty {
            // Cancel any pending or late-starting session so a delayed companion cannot activate the mic after timeout.
            if let pending = DictationSharedStore.readCommand(),
               pending.sessionID == abandonedSession {
                DictationSharedStore.clearCommand(matchingID: pending.id)
            }
            let cancelCommand = DictationRelayCommand(
                id: UUID().uuidString,
                sessionID: abandonedSession,
                kind: .cancel,
                mode: smartCleanup ? .smart : .verbatim,
                beforeCursor: nil,
                afterCursor: nil,
                capitalizeSentence: true,
                timestamp: Date().timeIntervalSince1970
            )
            DictationSharedStore.writeCommand(cancelCommand)
        }
        stopRelayObservation()
        usingRelay = false
        activeSessionID = ""
        state = .error(
            title: "Voice relay disconnected",
            message: "Monkey Keyboard’s voice relay stopped in the background. Tap Open App to start speaking again.",
            action: .launchCompanionApp
        )
    }

    private func handleLocalError(_ error: SpeechCaptureError) {
        localGeneration &+= 1
        localWorkTask?.cancel()
        localWorkTask = nil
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
                message: "Open Monkey Keyboard to start the private on-device voice relay.",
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

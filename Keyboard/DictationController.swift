import Security
import UIKit

/// Older versions put short-lived transcripts and cursor context in the shared Keychain.
/// Delete just that retired service. Retry on the next app launch if the device was locked.
enum LegacyDictationMigration {
    static func run(
        defaults: UserDefaults = .standard,
        delete: ([String: Any]) -> OSStatus = { SecItemDelete($0 as CFDictionary) }
    ) {
        let completed = "removedLegacyDictationRelay"
        guard !defaults.bool(forKey: completed) else { return }
        let status = delete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "xyz.depollsoft.monkeykeyboard.dictation"
        ])
        if status == errSecSuccess || status == errSecItemNotFound {
            defaults.set(true, forKey: completed)
        }
    }
}

/// Each microphone tap owns one recording. Cursor context and transcripts stay on device.
@MainActor
final class DictationController {
    enum ErrorAction: Equatable {
        case retry
        case openSettings
        case dismiss
    }

    enum State: Equatable {
        case idle
        case starting
        case listening(finalized: String, volatile: String, level: Float)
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

    private let engine: SpeechCaptureEngine
    private let cleaner: DictationTextRefining
    private var work: Task<Void, Never>?
    private var smartCleanup = true
    private var context = DictationCleanupContext()
    private var testTranscript: String?

    init(
        engine: SpeechCaptureEngine = OnDeviceSpeechEngine(),
        cleaner: DictationTextRefining = DictationCleaner.shared
    ) {
        self.engine = engine
        self.cleaner = cleaner
        engine.onUpdate = { [weak self] update in
            guard let self else { return }
            switch self.state {
            case .starting, .listening:
                self.state = .listening(
                    finalized: update.finalizedText, volatile: update.volatileText, level: update.audioLevel
                )
            default:
                break
            }
        }
        engine.onError = { [weak self] error in self?.fail(error) }
    }

    func setSmartCleanup(_ enabled: Bool) {
        smartCleanup = enabled
    }

    func start(input: SpeechInput, smartCleanup: Bool, context: DictationCleanupContext) {
        if state != .idle { cancel() }
        self.smartCleanup = smartCleanup
        self.context = context

        if case .keyboard(_, false) = input {
            state = .error(
                title: "Turn on Full Access",
                message: "In Settings, open Keyboards → MonkeyBoard and turn on Allow Full Access.",
                action: .openSettings
            )
            return
        }

        if case .app = input,
           let simulated = ProcessInfo.processInfo.environment["MONKEY_DICTATION_TEST_TRANSCRIPT"],
           !simulated.isEmpty {
            testTranscript = simulated
            state = .listening(finalized: "", volatile: simulated, level: 0.45)
            return
        }

        state = .starting
        work = Task { [weak self, engine] in
            guard !Task.isCancelled else { return }
            do {
                try await engine.start(input: input)
                guard !Task.isCancelled, let self else { return }
                if case .starting = self.state {
                    self.state = .listening(finalized: "", volatile: "", level: 0)
                }
                if self.smartCleanup { self.cleaner.prewarm() }
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error as? SpeechCaptureError ?? .failed(error.localizedDescription))
            }
        }
    }

    func finish() {
        guard case let .listening(finalized, volatile, level) = state else { return }
        state = .cleaning(raw: SpeechTranscriptUpdate(
            finalizedText: finalized, volatileText: volatile, audioLevel: level
        ).fullText)
        let mode: DictationCleanupMode = smartCleanup ? .smart : .verbatim
        let simulated = testTranscript
        // An injected UI-test transcript should be repeatable regardless of installed model assets.
        let refiner: DictationTextRefining = simulated == nil ? cleaner : RuleBasedDictationCleaner()
        testTranscript = nil
        work?.cancel()
        work = Task { [weak self, engine, context] in
            guard !Task.isCancelled else { return }
            let raw: String
            if let simulated {
                raw = simulated
            } else {
                raw = await engine.finish()
            }
            guard !Task.isCancelled else { return }
            self?.context = DictationCleanupContext()
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                self?.state = .idle
                return
            }
            let result = await refiner.clean(trimmed, mode: mode, context: context)
            guard !Task.isCancelled, let self else { return }
            self.state = .idle
            let text = result.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return }
            self.onDeliver?(Delivery(
                cleanedText: text, rawText: result.raw, usedSmartCleanup: mode == .smart,
                usedLocalLLM: result.usedLocalLLM
            ))
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        context = DictationCleanupContext()
        testTranscript = nil
        engine.cancel()
        state = .idle
    }

    private func fail(_ error: SpeechCaptureError) {
        work?.cancel()
        work = nil
        context = DictationCleanupContext()
        engine.cancel()
        let title: String
        let action: ErrorAction
        switch error {
        case .setupRequired:
            title = "Set up dictation"
            action = .dismiss
        case .microphonePermissionDenied:
            title = "Allow Microphone"
            action = .openSettings
        case .speechPermissionDenied:
            title = "Allow Speech Recognition"
            action = .openSettings
        case .recognizerUnavailable:
            title = "Speech model unavailable"
            action = .retry
        case .audioCaptureRestricted, .failed:
            title = "Dictation stopped"
            action = .retry
        }
        state = .error(title: title, message: error.localizedDescription, action: action)
    }
}

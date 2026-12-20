@preconcurrency import AVFoundation
import Foundation
import UIKit
@preconcurrency import Speech

enum SpeechCaptureError: LocalizedError, Equatable, Sendable {
    case setupRequired
    case microphonePermissionDenied
    case speechPermissionDenied
    case recognizerUnavailable
    case audioCaptureRestricted
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .setupRequired:
            "Open MonkeyBoard → Set Up → Enable Dictation, then return to your keyboard."
        case .microphonePermissionDenied:
            "Microphone access is turned off. Allow Microphone for MonkeyBoard in Settings."
        case .speechPermissionDenied:
            "Speech recognition is turned off. Allow Speech Recognition for MonkeyBoard in Settings."
        case .recognizerUnavailable:
            "On-device speech recognition isn't ready yet for this language."
        case .audioCaptureRestricted:
            "The microphone is unavailable. Check microphone access and try again."
        case .failed(let message):
            message
        }
    }
}

struct SpeechTranscriptUpdate: Equatable, Sendable {
    let finalizedText: String
    let volatileText: String
    let audioLevel: Float

    var fullText: String {
        switch (finalizedText.isEmpty, volatileText.isEmpty) {
        case (true, true): return ""
        case (false, true): return finalizedText
        case (true, false): return volatileText
        case (false, false):
            let needsSpace = !finalizedText.hasSuffix(" ") && !finalizedText.hasSuffix("\n")
                && !volatileText.hasPrefix(" ") && !volatileText.hasPrefix("\n")
            return finalizedText + (needsSpace ? " " : "") + volatileText
        }
    }
}

@MainActor
protocol SpeechCaptureEngine: AnyObject {
    var onUpdate: ((SpeechTranscriptUpdate) -> Void)? { get set }
    var onError: ((SpeechCaptureError) -> Void)? { get set }
    func start(input: SpeechInput) async throws
    func finish() async -> String
    func cancel()
}

enum SpeechInput {
    case app
    case keyboard(microphoneView: UIView, hasFullAccess: Bool)
}

/// Only the containing app can present the initial system consent dialogs.
@MainActor
enum DictationPermissions {
    static var issue: SpeechCaptureError? {
        check(microphone: AVAudioApplication.shared.recordPermission, speech: SFSpeechRecognizer.authorizationStatus())
    }

    static func check(
        microphone: AVAudioApplication.recordPermission, speech: SFSpeechRecognizerAuthorizationStatus
    ) -> SpeechCaptureError? {
        if microphone == .denied { return .microphonePermissionDenied }
        if speech == .denied || speech == .restricted { return .speechPermissionDenied }
        guard microphone == .granted, speech == .authorized else { return .setupRequired }
        return nil
    }

    static func request() async throws {
        let micGranted: Bool
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            micGranted = true
        case .denied:
            micGranted = false
        case .undetermined:
            micGranted = await AVAudioApplication.requestRecordPermission()
        @unknown default:
            micGranted = false
        }
        guard micGranted else { throw SpeechCaptureError.microphonePermissionDenied }

        try Task.checkCancellation()
        let speechStatus = await Self.requestSpeechAuthorization()
        guard speechStatus == .authorized else {
            throw SpeechCaptureError.speechPermissionDenied
        }
    }

    /// Runs outside `@MainActor` so Swift 6 does not assert main-queue execution
    /// when TCC delivers the Objective-C completion block on a background queue.
    nonisolated private static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }
}

/// On-device speech capture and transcription engine.
/// Prefers Apple's iOS 26+ SpeechAnalyzer + DictationTranscriber when its local asset is installed,
/// and automatically falls back to on-device SFSpeechRecognizer on iOS 18-25 or before model install.
@MainActor
final class OnDeviceSpeechEngine: SpeechCaptureEngine {
    var onUpdate: ((SpeechTranscriptUpdate) -> Void)?
    var onError: ((SpeechCaptureError) -> Void)?

    private let locale: Locale
    private var audioEngine: AVAudioEngine?
    private var isListening = false
    private var keyboardMicrophone: KeyboardMicrophone?
    private var audioSessionActive = false
    private var captureGeneration: UInt64 = 0
    private var finishingGeneration: UInt64?

    // SFSpeechRecognizer state
    private var sfRecognizer: SFSpeechRecognizer?
    private let sfRequestBox = LegacyRequestBox()
    private var sfTask: SFSpeechRecognitionTask?
    private var committedText = ""
    private var currentSegmentText = ""
    private var finishContinuation: CheckedContinuation<String, Never>?

    // iOS 26+ SpeechAnalyzer state (stored type-erased for iOS 18 deployment target)
    private var modernSession: AnyObject?
    private var latestLevel: Float = 0

    init(locale: Locale = Locale(identifier: "en_US")) {
        self.locale = locale
    }

    func start(input: SpeechInput) async throws {
        cancel()
        let generation = captureGeneration
        switch input {
        case .app:
            try await DictationPermissions.request()
            try Task.checkCancellation()
            guard captureGeneration == generation else { throw CancellationError() }
            try configureAudioSession()
        case .keyboard(_, let hasFullAccess):
            guard hasFullAccess else { throw SpeechCaptureError.audioCaptureRestricted }
            if let issue = DictationPermissions.issue { throw issue }
        }

        // Both sources feed the same on-device recognizers. Never open a native audio session
        // or request system permissions from the keyboard extension.
        if #available(iOS 26.0, *) {
            await prepareModernTranscriber(generation: generation)
        }
        try Task.checkCancellation()
        guard captureGeneration == generation else { throw CancellationError() }
        if modernSession == nil {
            try startLegacySFSpeechRecognizer(generation: generation)
        }

        let append: @Sendable (AVAudioPCMBuffer) -> Void
        if #available(iOS 26.0, *), let session = modernSession as? ModernSpeechSession {
            append = { [weak session] buffer in session?.append(buffer) }
        } else {
            append = { [sfRequestBox] buffer in sfRequestBox.append(buffer) }
        }
        let onBuffer: @Sendable (AVAudioPCMBuffer) -> Void = { [weak self] buffer in
            append(buffer)
            let level = Self.computeAudioLevel(from: buffer)
            Task { @MainActor [weak self] in
                guard let self, self.isListening, self.captureGeneration == generation else { return }
                self.latestLevel = self.latestLevel * 0.45 + level * 0.55
                self.onUpdate?(SpeechTranscriptUpdate(
                    finalizedText: self.committedText,
                    volatileText: self.currentSegmentText,
                    audioLevel: self.latestLevel
                ))
            }
        }

        switch input {
        case .app:
            try startNativeMicrophone(onBuffer: onBuffer)
        case .keyboard(let view, _):
            let microphone = KeyboardMicrophone()
            keyboardMicrophone = microphone
            try await microphone.start(in: view, onBuffer: onBuffer) { [weak self] error in
                self?.handleCaptureFailure(error, generation: generation)
            }
            guard captureGeneration == generation else { throw CancellationError() }
        }
        isListening = true
    }

    func finish() async -> String {
        let activeGeneration = captureGeneration
        guard isListening else {
            let transcript = combinedTranscript()
            cancel()
            return transcript
        }
        isListening = false
        finishingGeneration = activeGeneration

        stopAudioTap()

        if #available(iOS 26.0, *), let modern = modernSession as? ModernSpeechSession {
            modernSession = nil
            let finalText = await modern.finish()
            guard captureGeneration == activeGeneration else {
                return finalText
            }
            finishingGeneration = nil
            captureGeneration &+= 1
            if !finalText.isEmpty {
                committedText = finalText
                currentSegmentText = ""
            }
            let result = combinedTranscript()
            deactivateAudioSessionIfNeeded()
            return result
        }

        sfRequestBox.endAudio()
        let result: String = await withCheckedContinuation { continuation in
            finishContinuation = continuation
            // Bound wait so a quiet/stalled recognizer never hangs the UI, scoped to this generation.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(900))
                self?.resolveFinishContinuation(for: activeGeneration)
            }
        }
        if captureGeneration == activeGeneration {
            finishingGeneration = nil
            captureGeneration &+= 1
            cleanupLegacyRecognizer()
            deactivateAudioSessionIfNeeded()
        }
        return result
    }

    // Release the microphone synchronously, even if the extension is about to be suspended.
    func cancel() {
        captureGeneration &+= 1
        isListening = false
        finishingGeneration = nil
        stopAudioTap()
        deactivateAudioSessionIfNeeded()
        if #available(iOS 26.0, *), let modern = modernSession as? ModernSpeechSession {
            modernSession = nil
            Task { await modern.cancel() }
        }
        cleanupLegacyRecognizer()
        resolveFinishContinuation()
        committedText = ""
        currentSegmentText = ""
        latestLevel = 0
    }

    private func handleCaptureFailure(_ error: SpeechCaptureError, generation: UInt64) {
        guard captureGeneration == generation else { return }
        cancel()
        onError?(error)
    }

    /// Wraps a buffer callback outside `@MainActor` so Swift 6 never emits a main-actor
    /// executor check when invoked from CoreAudio's realtime IO thread.
    nonisolated static func makeNonIsolatedBufferHandler(
        _ onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { buffer in
            onBuffer(buffer)
        }
    }

    /// Installs an audio tap outside `@MainActor` using `format: nil` so Swift 6 never emits
    /// a main-actor executor assertion on CoreAudio's realtime IO thread, and AVAudioEngine
    /// always uses the live hardware format even across Bluetooth/speaker route changes.
    nonisolated private static func installAudioTap(
        on inputNode: AVAudioInputNode,
        bufferSize: AVAudioFrameCount,
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) {
        let handler = makeNonIsolatedBufferHandler(onBuffer)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: nil) { buffer, _ in
            handler(buffer)
        }
    }

    /// Starts an SFSpeechRecognitionTask outside `@MainActor` so Speech's background
    /// callback queue never trips Swift 6 main-actor isolation assertions.
    nonisolated private static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onResult: @escaping @Sendable (String?, Bool, Error?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            onResult(result?.bestTranscription.formattedString, result?.isFinal ?? false, error)
        }
    }

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.duckOthers, .allowBluetoothHFP, .defaultToSpeaker]
            )
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            audioSessionActive = true
        } catch let error as NSError {
            let code = error.code
            if code == Int(AVAudioSession.ErrorCode.cannotStartRecording.rawValue)
                || code == 561017449 || code == 561145187 {
                throw SpeechCaptureError.audioCaptureRestricted
            }
            throw SpeechCaptureError.failed(error.localizedDescription)
        }
    }

    private func deactivateAudioSessionIfNeeded() {
        guard audioSessionActive else { return }
        audioSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func startNativeMicrophone(onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw SpeechCaptureError.audioCaptureRestricted
        }
        audioEngine = engine
        Self.installAudioTap(on: input, bufferSize: 1024, onBuffer: onBuffer)
        engine.prepare()
        try engine.start()
    }

    private func stopAudioTap() {
        keyboardMicrophone?.stop()
        keyboardMicrophone = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engine.reset()
        }
        audioEngine = nil
    }

    // MARK: - iOS 26+ SpeechAnalyzer + DictationTranscriber

    @available(iOS 26.0, *)
    private func prepareModernTranscriber(generation: UInt64) async {
        let targetLocale = await DictationTranscriber.supportedLocale(equivalentTo: locale)
            ?? Locale(identifier: "en_US")
        guard captureGeneration == generation else { return }

        let transcriber = DictationTranscriber(
            locale: targetLocale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.volatileResults, .frequentFinalization],
            attributeOptions: []
        )
        let status = await AssetInventory.status(forModules: [transcriber])
        guard captureGeneration == generation else { return }

        if status == .supported {
            // Start installing the on-device speech asset in the background for next time,
            // while using SFSpeechRecognizer immediately so this dictation has zero wait.
            Task.detached(priority: .utility) {
                if let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try? await request.downloadAndInstall()
                }
            }
            return
        }
        guard status == .installed else { return }

        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber]
        ), captureGeneration == generation else { return }

        let session = ModernSpeechSession(
            transcriber: transcriber,
            analyzerFormat: analyzerFormat,
            onTranscript: { [weak self] finalized, volatile in
                Task { @MainActor in
                    guard let self, self.captureGeneration == generation else { return }
                    self.committedText = finalized
                    self.currentSegmentText = volatile
                    self.onUpdate?(SpeechTranscriptUpdate(
                        finalizedText: finalized,
                        volatileText: volatile,
                        audioLevel: self.latestLevel
                    ))
                }
            },
            onFailure: { [weak self] message in
                Task { @MainActor in
                    self?.handleCaptureFailure(.failed(message), generation: generation)
                }
            }
        )

        do {
            try await session.start()
            guard captureGeneration == generation else {
                await session.cancel()
                return
            }
            modernSession = session
        } catch {
            await session.cancel()
        }
    }

    // MARK: - SFSpeechRecognizer Fallback (iOS 18+ and before DictationTranscriber asset install)

    private func startLegacySFSpeechRecognizer(generation: UInt64) throws {
        guard let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(),
              recognizer.isAvailable,
              recognizer.supportsOnDeviceRecognition else {
            throw SpeechCaptureError.recognizerUnavailable
        }
        sfRecognizer = recognizer
        beginLegacyRecognitionSegment(recognizer: recognizer, generation: generation)
    }

    private func beginLegacyRecognitionSegment(recognizer: SFSpeechRecognizer, generation: UInt64) {
        sfTask?.cancel()
        sfTask = nil

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.taskHint = .dictation
        request.requiresOnDeviceRecognition = true
        sfRequestBox.set(request)

        sfTask = Self.startRecognitionTask(recognizer: recognizer, request: request) { [weak self] transcript, isFinal, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Only accept callbacks belonging to the active capture or the specific capture being finalized.
                let isFinishingThis = self.finishingGeneration == generation
                let isActive = self.captureGeneration == generation && !isFinishingThis
                guard isActive || isFinishingThis else { return }
                if let transcript {
                    if isFinal {
                        self.committedText = Self.joinSegments(self.committedText, transcript)
                        self.currentSegmentText = ""
                        self.onUpdate?(SpeechTranscriptUpdate(
                            finalizedText: self.committedText,
                            volatileText: "",
                            audioLevel: self.latestLevel
                        ))
                        if isActive {
                            // Restart recognition seamlessly after an automatic finalization pause/limit.
                            self.beginLegacyRecognitionSegment(recognizer: recognizer, generation: generation)
                        } else if isFinishingThis {
                            self.resolveFinishContinuation(for: generation)
                        }
                    } else {
                        self.currentSegmentText = transcript
                        self.onUpdate?(SpeechTranscriptUpdate(
                            finalizedText: self.committedText,
                            volatileText: transcript,
                            audioLevel: self.latestLevel
                        ))
                    }
                }
                if let error {
                    let nsError = error as NSError
                    let isCancellation = nsError.domain == "kAFAssistantErrorDomain" && [216, 209, 1110].contains(nsError.code)
                    if isFinishingThis {
                        self.resolveFinishContinuation(for: generation)
                    } else if isActive && !isCancellation {
                        self.handleCaptureFailure(.failed(error.localizedDescription), generation: generation)
                    }
                }
            }
        }
    }

    private func cleanupLegacyRecognizer() {
        sfTask?.cancel()
        sfTask = nil
        sfRequestBox.set(nil)
        sfRecognizer = nil
    }

    private func resolveFinishContinuation(for generation: UInt64? = nil) {
        if let generation, let expected = finishingGeneration, expected != generation {
            return
        }
        guard let continuation = finishContinuation else { return }
        finishContinuation = nil
        continuation.resume(returning: combinedTranscript())
    }

    private func combinedTranscript() -> String {
        Self.joinSegments(committedText, currentSegmentText)
    }

    private static func joinSegments(_ a: String, _ b: String) -> String {
        let left = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        return "\(left) \(right)"
    }

    nonisolated private static func computeAudioLevel(from buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let frames = Int(buffer.frameLength)
        let samples = channelData[0]
        var sumSquares: Float = 0
        let strideStep = max(1, frames / 128)
        var count = 0
        var i = 0
        while i < frames {
            let s = samples[i]
            sumSquares += s * s
            count += 1
            i += strideStep
        }
        guard count > 0 else { return 0 }
        let rms = sqrt(sumSquares / Float(count))
        let db = 20 * log10(max(rms, 0.00001))
        // Map roughly -52 dB .. -10 dB into 0 .. 1 for a lively waveform.
        let normalized = (db + 52) / 42
        return min(1, max(0, normalized))
    }
}

/// Thread-safe holder so CoreAudio's tap thread always appends into the active SFSpeech request,
/// even across seamless segment restarts.
private final class LegacyRequestBox: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ newRequest: SFSpeechAudioBufferRecognitionRequest?) {
        lock.withLock {
            request = newRequest
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        let active = lock.withLock { request }
        active?.append(buffer)
    }

    func endAudio() {
        let active = lock.withLock { request }
        active?.endAudio()
    }
}

@available(iOS 26.0, *)
private final class ModernSpeechSession: @unchecked Sendable {
    private let transcriber: DictationTranscriber
    private let analyzer: SpeechAnalyzer
    private let analyzerFormat: AVAudioFormat
    private let converterLock = NSLock()
    private var converter: AVAudioConverter?
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private let inputStream: AsyncStream<AnalyzerInput>
    private let onTranscript: @Sendable (String, String) -> Void
    private let onFailure: @Sendable (String) -> Void
    private var resultsTask: Task<Void, Never>?

    private let stateLock = NSLock()
    private var finalizedSegments = [String]()
    private var latestVolatile = ""

    init(
        transcriber: DictationTranscriber,
        analyzerFormat: AVAudioFormat,
        onTranscript: @escaping @Sendable (String, String) -> Void,
        onFailure: @escaping @Sendable (String) -> Void
    ) {
        self.transcriber = transcriber
        self.analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzerFormat = analyzerFormat
        var captured: AsyncStream<AnalyzerInput>.Continuation!
        self.inputStream = AsyncStream<AnalyzerInput>(bufferingPolicy: .bufferingNewest(64)) { continuation in
            captured = continuation
        }
        self.inputContinuation = captured
        self.onTranscript = onTranscript
        self.onFailure = onFailure
    }

    func start() async throws {
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
        try await analyzer.start(inputSequence: inputStream)
        let transcriber = self.transcriber
        resultsTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                for try await result in transcriber.results {
                    guard let self else { break }
                    let piece = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    let (finalized, volatile) = self.record(piece: piece, isFinal: result.isFinal)
                    self.onTranscript(finalized, volatile)
                }
            } catch is CancellationError {
                return
            } catch {
                self?.onFailure(error.localizedDescription)
            }
        }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let converted = convertIfNeeded(buffer) else { return }
        inputContinuation.yield(AnalyzerInput(buffer: converted))
    }

    func finish() async -> String {
        inputContinuation.finish()
        try? await analyzer.finalizeAndFinishThroughEndOfInput()
        if let task = resultsTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await task.value }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(700))
                    task.cancel()
                }
                await group.next()
                group.cancelAll()
            }
        }
        resultsTask?.cancel()
        resultsTask = nil
        return fullText()
    }

    func cancel() async {
        inputContinuation.finish()
        resultsTask?.cancel()
        resultsTask = nil
        await analyzer.cancelAndFinishNow()
    }

    private func record(piece: String, isFinal: Bool) -> (String, String) {
        stateLock.withLock {
            if isFinal {
                if !piece.isEmpty { finalizedSegments.append(piece) }
                latestVolatile = ""
            } else {
                latestVolatile = piece
            }
            return (finalizedSegments.joined(separator: " "), latestVolatile)
        }
    }

    private func fullText() -> String {
        stateLock.withLock {
            let finalized = finalizedSegments.joined(separator: " ")
            if finalized.isEmpty { return latestVolatile }
            if latestVolatile.isEmpty { return finalized }
            return "\(finalized) \(latestVolatile)"
        }
    }

    private func convertIfNeeded(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if buffer.format == analyzerFormat {
            return copyBuffer(buffer)
        }
        let activeConverter: AVAudioConverter? = converterLock.withLock {
            if let existing = converter, existing.inputFormat == buffer.format {
                return existing
            }
            let created = AVAudioConverter(from: buffer.format, to: analyzerFormat)
            converter = created
            return created
        }
        guard let activeConverter else { return nil }
        let ratio = analyzerFormat.sampleRate / max(1, buffer.format.sampleRate)
        let capacity = AVAudioFrameCount(max(1, ceil(Double(buffer.frameLength) * ratio) + 16))
        guard let output = AVAudioPCMBuffer(pcmFormat: analyzerFormat, frameCapacity: capacity) else { return nil }
        var provided = false
        var error: NSError?
        let status = activeConverter.convert(to: output, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard error == nil, status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    private func copyBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        if let src = source.floatChannelData, let dst = copy.floatChannelData {
            let channels = Int(source.format.channelCount)
            let bytes = Int(source.frameLength) * MemoryLayout<Float>.size
            for ch in 0..<channels {
                memcpy(dst[ch], src[ch], bytes)
            }
            return copy
        }
        if let src = source.int16ChannelData, let dst = copy.int16ChannelData {
            let channels = Int(source.format.channelCount)
            let bytes = Int(source.frameLength) * MemoryLayout<Int16>.size
            for ch in 0..<channels {
                memcpy(dst[ch], src[ch], bytes)
            }
            return copy
        }
        return source
    }
}

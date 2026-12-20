@preconcurrency import AVFoundation
import UIKit
import WebKit

/// One WebKit microphone per tap. Its only document is the microphone icon beside the
/// keyboard's level meter. Audio flows one way, from that document into Apple's Speech APIs.
@MainActor
final class KeyboardMicrophone: NSObject, WKUIDelegate, WKNavigationDelegate, WKScriptMessageHandler {
    private static let origin = URL(string: "https://dictation.monkeyboard.invalid/")!
    private static let channel = "microphone"

    // The panel owns the web view. Its message handler retains us until stop().
    private weak var webView: WKWebView?
    private var beganNavigation = false
    private var firstBuffer: CheckedContinuation<Void, Error>?
    private var onBuffer: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var onFailure: ((SpeechCaptureError) -> Void)?
    private var watchdog: Task<Void, Never>?
    private var deadline = ContinuousClock.now

    func start(
        in container: UIView,
        configuration: WKWebViewConfiguration = WKWebViewConfiguration(),
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
        onFailure: @escaping (SpeechCaptureError) -> Void
    ) async throws {
        guard container.window != nil else { throw SpeechCaptureError.audioCaptureRestricted }
        try Task.checkCancellation()
        configuration.websiteDataStore = .nonPersistent()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.userContentController.add(self, name: Self.channel)
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.captureScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))

        let view = WKWebView(frame: container.bounds, configuration: configuration)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.accessibilityElementsHidden = true
        view.uiDelegate = self
        view.navigationDelegate = self
        container.addSubview(view)
        webView = view
        self.onBuffer = onBuffer
        self.onFailure = onFailure
        // Cold WebKit processes can take longer to launch than an already-loaded
        // microphone takes to produce samples. Keep Cancel available throughout.
        deadline = .now + .seconds(30)
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self else { return }
                if ContinuousClock.now >= self.deadline {
                    self.fail(self.firstBuffer == nil ? .audioCaptureRestricted :
                        .failed("Dictation took too long to start. Try again."))
                    return
                }
            }
        }

        // Loading a page or obtaining a stream is insufficient to show "Listening".
        try await withCheckedThrowingContinuation { continuation in
            firstBuffer = continuation
            view.loadHTMLString(Self.document, baseURL: Self.origin)
        }
    }

    func stop() {
        watchdog?.cancel()
        watchdog = nil
        onBuffer = nil
        onFailure = nil
        let view = webView
        webView = nil
        view?.configuration.userContentController.removeScriptMessageHandler(forName: Self.channel)
        view?.setMicrophoneCaptureState(.none, completionHandler: nil)
        view?.evaluateJavaScript("window.stopCapture?.()", completionHandler: nil)
        view?.stopLoading()
        view?.removeFromSuperview()
        firstBuffer?.resume(throwing: CancellationError())
        firstBuffer = nil
    }

    private func fail(_ error: SpeechCaptureError) {
        let started = firstBuffer == nil
        let notify = onFailure
        firstBuffer?.resume(throwing: error)
        firstBuffer = nil
        stop()
        if started { notify?(error) }
    }

    private func isCaptureOrigin(_ origin: WKSecurityOrigin) -> Bool {
        origin.protocol == Self.origin.scheme && origin.host == Self.origin.host
    }

    func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        guard webView === self.webView, webView.window != nil, firstBuffer != nil,
              type == .microphone, frame.isMainFrame, isCaptureOrigin(origin),
              DictationPermissions.issue == nil else { return .deny }
        return .grant
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        // loadHTMLString uses a secure base URL for media capture. Never fetch a remote page.
        guard webView === self.webView, !beganNavigation, action.targetFrame?.isMainFrame == true,
              action.navigationType == .other, action.request.url == Self.origin ||
              action.request.url?.absoluteString == "about:blank" else { return .cancel }
        beganNavigation = true
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === self.webView, firstBuffer != nil {
            deadline = .now + .seconds(10)
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView === self.webView { fail(.audioCaptureRestricted) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView { fail(.audioCaptureRestricted) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if webView === self.webView { fail(.audioCaptureRestricted) }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let webView, message.webView === webView, message.frameInfo.isMainFrame,
              isCaptureOrigin(message.frameInfo.securityOrigin) else { return }
        guard webView.window != nil, let packet = message.body as? [String: Any],
              let rate = packet["rate"] as? Double, let pcm = packet["pcm"] as? String,
              let buffer = Self.decode(pcm, sampleRate: rate) else {
            fail(DictationPermissions.issue ?? .audioCaptureRestricted)
            return
        }
        deadline = .now + .seconds(3)
        onBuffer?(buffer)
        firstBuffer?.resume()
        firstBuffer = nil
    }

    /// Web Audio emits 2,048 mono Float32 samples per message at the context's actual rate.
    static func decode(_ pcm: String, sampleRate: Double) -> AVAudioPCMBuffer? {
        let frames: AVAudioFrameCount = 2048
        let byteCount = Int(frames) * MemoryLayout<Float>.size
        guard (8_000...192_000).contains(sampleRate),
              pcm.utf8.count == ((byteCount + 2) / 3) * 4,
              let data = Data(base64Encoded: pcm), data.count == byteCount,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = frames
        data.copyBytes(to: UnsafeMutableRawPointer(samples).assumingMemoryBound(to: UInt8.self), count: byteCount)
        return buffer
    }

    private static let document = """
    <!doctype html>
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'">
    <style>body{margin:0;color:#007e70}@media(prefers-color-scheme:dark){body{color:#50d9c1}}</style>
    <svg viewBox="0 0 24 30" xmlns="http://www.w3.org/2000/svg">
      <rect x="8" y="4" width="8" height="14" rx="4" fill="currentColor"/>
      <path d="M4 14a8 8 0 0 0 16 0M12 22v4M8 26h8" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>
    </svg>
    """

    private static let captureScript = """
    (() => {
        const send = packet => window.webkit.messageHandlers.microphone.postMessage(packet);
        let stream, context, source, processor;
        let stopped = false;
        window.stopCapture = () => {
            stopped = true;
            stream?.getTracks().forEach(track => track.stop());
            if (processor) {
                processor.onaudioprocess = null;
                processor.disconnect();
            }
            source?.disconnect();
            context?.close();
        };
        function interrupted() {
            if (stopped) return;
            window.stopCapture();
            send({interrupted: true});
        }
        window.addEventListener('pagehide', interrupted);
        document.addEventListener('visibilitychange', () => { if (document.hidden) interrupted(); });

        async function start() {
            stream = await navigator.mediaDevices.getUserMedia({audio: {channelCount: 1}, video: false});
            if (stopped) { window.stopCapture(); return; }
            const track = stream.getAudioTracks()[0];
            track.onended = track.onmute = interrupted;
            context = new AudioContext();
            source = context.createMediaStreamSource(stream);
            processor = context.createScriptProcessor(2048, 1, 1);
            processor.onaudioprocess = event => {
                if (stopped) return;
                const samples = event.inputBuffer.getChannelData(0);
                const bytes = new Uint8Array(samples.buffer, samples.byteOffset, samples.byteLength);
                send({rate: context.sampleRate, pcm: btoa(String.fromCharCode(...bytes))});
            };
            source.connect(processor);
            // Nothing is written to the output buffer. The microphone is never played back.
            processor.connect(context.destination);
            await context.resume();
        }
        start().catch(interrupted);
    })();
    """
}

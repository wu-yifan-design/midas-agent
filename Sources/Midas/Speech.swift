import AVFoundation
import Speech

/// Push-to-talk speech recognition. Call `start()` and `stop()` from the main thread;
/// `onPartial` is delivered on the main thread.
///
/// Two engines sit behind this: Apple's newer on-device transcriber on macOS 26 and later
/// (see ModernSpeech.swift), and the classic recognizer everywhere else or while the new
/// engine's model is still downloading.
final class SpeechListener {
    var onPartial: ((String) -> Void)?
    /// Words likely to be spoken (names of things in the pointed window). Set before `start()`.
    var hints: [String] = []
    private(set) var transcript = ""
    private(set) var lastError: String?

    private var recognizer: SFSpeechRecognizer?
    private var recognizerLocale: String?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var finished = true
    private var session = 0

    /// Holds a `ModernTranscriber` on macOS 26+. Typed loosely because stored properties
    /// cannot be marked with availability.
    private var modernBox: AnyObject?
    private var usingModern = false

    // MARK: Permissions

    static var microphoneAllowed: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    static var speechAllowed: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    /// True when the system has never asked about the microphone, so asking shows the prompt.
    static var microphoneUndecided: Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
    }

    static var speechUndecided: Bool {
        SFSpeechRecognizer.authorizationStatus() == .notDetermined
    }

    static func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
    }

    static func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { _ in }
    }

    @MainActor
    static func authorizeVoice() async -> Bool {
        if microphoneUndecided { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        guard microphoneAllowed else { return false }
        if speechUndecided {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                SFSpeechRecognizer.requestAuthorization { _ in done.resume() }
            }
        }
        return speechAllowed
    }

    // MARK: Engines

    /// One line for the Setup window saying which engine is in use.
    var engineStatus: String {
        if Config.classicSpeech { return "Using the classic engine (chosen in defaults)." }
        if #available(macOS 26.0, *), let modern = modernBox as? ModernTranscriber {
            return modern.isReady
                ? modern.readyStatus
                : "New engine: \(modern.status). Using the classic engine meanwhile."
        }
        return "Using the classic engine (the new one needs macOS 26)."
    }

    /// Gets the new engine ready in the background: model download if needed, then warm-up.
    /// Call at launch and whenever the speech language changes.
    func prepareModern() {
        guard Self.microphoneAllowed, Self.speechAllowed, !Config.classicSpeech else { return }
        guard #available(macOS 26.0, *) else { return }
        let modern = (modernBox as? ModernTranscriber) ?? ModernTranscriber()
        modernBox = modern
        let localeID = Config.speechLocale
        Task { @MainActor in
            await modern.prepare(localeID: localeID)
        }
    }

    /// Gets the audio hardware ready at launch so the first word of the first command is not clipped.
    /// The microphone itself stays off until the hotkey is held.
    func prewarm() {
        guard SpeechListener.microphoneAllowed else { return }
        _ = engine.inputNode
        engine.prepare()
    }

    /// Hints that arrive after listening has started (gathered in the background).
    func updateHints(_ words: [String]) {
        hints = words
        if usingModern, #available(macOS 26.0, *), let modern = modernBox as? ModernTranscriber {
            modern.updateHints(words)
        }
    }

    /// Recognizer for the language chosen in Settings (system language when empty).
    private func currentRecognizer() -> SFSpeechRecognizer? {
        let wanted = Config.speechLocale
        if recognizer == nil || recognizerLocale != wanted {
            recognizer = wanted.isEmpty ? SFSpeechRecognizer() : SFSpeechRecognizer(locale: Locale(identifier: wanted))
            recognizerLocale = wanted
        }
        return recognizer
    }

    // MARK: Listening

    func start() throws {
        cancel()
        transcript = ""
        lastError = nil
        session += 1
        let current = session

        guard SpeechListener.speechAllowed else {
            throw MidasError("Allow Speech Recognition for Midas (menu-bar icon → Setup)")
        }
        guard SpeechListener.microphoneAllowed else {
            throw MidasError("Allow Microphone for Midas (menu-bar icon → Setup)")
        }

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0 else { throw MidasError("No microphone input available") }
        // If the engine stopped itself earlier (audio device change), its tap is still installed
        // and a second installTap would raise. Removing a tap that is not there is harmless.
        input.removeTap(onBus: 0)

        // New engine, when it is ready.
        if !Config.classicSpeech, #available(macOS 26.0, *),
           let modern = modernBox as? ModernTranscriber, let feed = modern.begin(hints: hints) {
            modern.onText = { [weak self] text in
                guard let self, self.session == current else { return }
                self.transcript = text
                self.onPartial?(text)
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
                feed(buffer)
            }
            engine.prepare()
            do {
                try engine.start()
            } catch {
                input.removeTap(onBus: 0)
                modern.cancel()
                throw MidasError("Could not start the microphone: \(error.localizedDescription)")
            }
            usingModern = true
            finished = false
            return
        }

        // Classic engine.
        usingModern = false
        guard let recognizer = currentRecognizer() else {
            throw MidasError("Speech recognition does not support the language set in Settings")
        }
        guard recognizer.isAvailable else {
            throw MidasError("Speech recognition is unavailable (is Dictation enabled?)")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.contextualStrings = hints
        if recognizer.supportsOnDeviceRecognition { request.requiresOnDeviceRecognition = true }

        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw MidasError("Could not start the microphone: \(error.localizedDescription)")
        }

        self.request = request
        finished = false
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let message = error?.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == current else { return }
                if let text {
                    self.transcript = text
                    self.onPartial?(text)
                }
                if let message, self.transcript.isEmpty { self.lastError = message }
                if isFinal || message != nil { self.finished = true }
            }
        }
    }

    /// Stops recording and waits briefly for the final transcript.
    @MainActor
    func stop() async -> String {
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }

        if usingModern, #available(macOS 26.0, *), let modern = modernBox as? ModernTranscriber {
            modern.finish()
            var waited = 0
            while !modern.finished && waited < 60 { // up to 3 s
                try? await Task.sleep(nanoseconds: 50_000_000)
                waited += 1
            }
            if !modern.transcript.isEmpty { transcript = modern.transcript }
            if transcript.isEmpty { lastError = modern.lastError }
            if !modern.finished { modern.cancel() }
            usingModern = false
            finished = true
            session += 1
            return transcript
        }

        request?.endAudio()
        var waited = 0
        while !finished && waited < 30 { // up to 1.5 s
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        task?.cancel()
        task = nil
        request = nil
        finished = true
        session += 1 // ignore late callbacks
        return transcript
    }

    func cancel() {
        if engine.isRunning {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
        }
        if usingModern, #available(macOS 26.0, *), let modern = modernBox as? ModernTranscriber {
            modern.cancel()
        }
        usingModern = false
        task?.cancel()
        task = nil
        request = nil
        finished = true
    }
}

import AVFoundation
import Speech

/// Apple's newer on-device speech engine (SpeechAnalyzer + SpeechTranscriber, macOS 26+).
/// More accurate than the classic recognizer, and audio never leaves the Mac.
///
/// One analyzer is created per utterance; the language model stays loaded for the life of the app.
/// Call everything from the main thread. `onText` is delivered on the main thread.
@available(macOS 26.0, *)
final class ModernTranscriber: @unchecked Sendable {
    var onText: ((String) -> Void)?
    private(set) var isReady = false
    private(set) var status = "not prepared yet"
    private(set) var transcript = ""
    private(set) var finished = true
    private(set) var lastError: String?

    private static let options = SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .processLifetime)

    private var locale: Locale?
    private var format: AVAudioFormat?
    private var preparedLocaleID: String?

    // The utterance in progress.
    private var session = 0
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var startTask: Task<Void, Never>?

    /// Downloads the language model if it is missing, learns the audio format the engine wants,
    /// and loads the model so the first command does not wait for it. Safe to call again.
    @MainActor
    func prepare(localeID: String) async {
        if isReady, preparedLocaleID == localeID { return }
        isReady = false
        status = "preparing"

        let wanted = localeID.isEmpty ? Locale.current : Locale(identifier: localeID)
        guard let supported = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) else {
            status = "this language is not supported"
            return
        }
        let probe = SpeechTranscriber(locale: supported, preset: .progressiveTranscription)
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [probe]) {
                status = "downloading the speech model"
                try await request.downloadAndInstall()
            }
        } catch {
            status = "speech model unavailable (\(error.localizedDescription))"
            return
        }
        guard let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe]) else {
            status = "no compatible audio format"
            return
        }

        locale = supported
        format = best
        preparedLocaleID = localeID
        isReady = true
        status = "ready"

        let warm = SpeechAnalyzer(modules: [probe], options: Self.options)
        try? await warm.prepareToAnalyze(in: best)
    }

    /// Starts an utterance and returns the function to feed microphone buffers to (called on the
    /// audio thread). Audio is queued from this moment, so nothing is lost while the analyzer starts.
    /// `hints` are words likely to be spoken, such as names of things on screen.
    func begin(hints: [String]) -> (@Sendable (AVAudioPCMBuffer) -> Void)? {
        guard isReady, let locale, let format else { return nil }
        session += 1
        let current = session
        transcript = ""
        lastError = nil
        finished = false

        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        input = continuation
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber], options: Self.options)
        self.analyzer = analyzer

        // Collect results until the analyzer finishes. Volatile results replace each other;
        // final ones accumulate.
        Task { [weak self] in
            var finalized = ""
            var failure: String?
            do {
                for try await result in transcriber.results {
                    let piece = String(result.text.characters)
                    let text: String
                    if result.isFinal {
                        finalized += piece
                        text = finalized
                    } else {
                        text = finalized + piece
                    }
                    await MainActor.run { [weak self] in self?.publish(text, session: current) }
                }
            } catch {
                failure = error.localizedDescription
            }
            let problem = failure
            await MainActor.run { [weak self] in self?.complete(session: current, error: problem) }
        }

        startTask = Task { [weak self] in
            do {
                if !hints.isEmpty {
                    try? await analyzer.setContext(Self.context(hints))
                }
                try await analyzer.start(inputSequence: stream)
            } catch {
                let problem = error.localizedDescription
                await MainActor.run { [weak self] in self?.complete(session: current, error: problem) }
            }
        }

        let converter = BufferConverter()
        return { buffer in
            guard let converted = converter.convert(buffer, to: format) else { return }
            continuation.yield(AnalyzerInput(buffer: converted))
        }
    }

    /// Adds hints after the utterance has started (they are gathered in the background).
    func updateHints(_ hints: [String]) {
        guard !finished, !hints.isEmpty, let analyzer else { return }
        Task { try? await analyzer.setContext(Self.context(hints)) }
    }

    /// Ends the utterance. `finished` turns true once the last words have been transcribed.
    func finish() {
        input?.finish()
        input = nil
        let analyzer = self.analyzer
        let starting = startTask
        Task {
            await starting?.value
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
        }
    }

    func cancel() {
        session += 1 // ignore whatever is still in flight
        input?.finish()
        input = nil
        finished = true
        let analyzer = self.analyzer
        self.analyzer = nil
        Task { await analyzer?.cancelAndFinishNow() }
    }

    private func publish(_ text: String, session: Int) {
        guard session == self.session else { return }
        transcript = text
        onText?(text)
    }

    private func complete(session: Int, error: String?) {
        guard session == self.session else { return }
        if let error, transcript.isEmpty { lastError = error }
        finished = true
    }

    private static func context(_ hints: [String]) -> AnalysisContext {
        let context = AnalysisContext()
        context.contextualStrings[.general] = hints
        return context
    }
}

/// Converts microphone buffers to the format the analyzer wants. Used from the audio thread only.
@available(macOS 26.0, *)
private final class BufferConverter: @unchecked Sendable {
    private final class Flag: @unchecked Sendable {
        var used = false
    }

    private var converter: AVAudioConverter?

    func convert(_ buffer: AVAudioPCMBuffer, to format: AVAudioFormat) -> AVAudioPCMBuffer? {
        if buffer.format == format { return buffer }
        if converter == nil || converter?.inputFormat != buffer.format || converter?.outputFormat != format {
            converter = AVAudioConverter(from: buffer.format, to: format)
            converter?.primeMethod = .none // no silence padding at the start of each buffer
        }
        guard let converter else { return nil }

        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }

        let flag = Flag()
        var failure: NSError?
        let result = converter.convert(to: output, error: &failure) { _, inputStatus in
            if flag.used {
                inputStatus.pointee = .noDataNow
                return nil
            }
            flag.used = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard result != .error, output.frameLength > 0 else { return nil }
        return output
    }
}

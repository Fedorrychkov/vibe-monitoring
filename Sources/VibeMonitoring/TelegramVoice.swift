import Foundation
import Speech
import VibeMonitoringCore

enum TelegramVoice {
    static func availability(_ language: String) -> String? {
        guard AgentActions.find("ffmpeg") != nil else { return "Install ffmpeg to decode Telegram audio." }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { return "Allow Speech Recognition on this Mac." }
        guard SFSpeechRecognizer(locale: Locale(identifier: language))?.supportsOnDeviceRecognition == true else {
            return "On-device speech is unavailable for this language. Check macOS Dictation languages."
        }
        return nil
    }

    /// The bot supplies bytes only. No remote paths, playlists, other demuxers or network protocols.
    static func transcribe(_ data: Data, locale: String) async throws -> String {
        guard availability(locale) == nil, let ffmpeg = AgentActions.find("ffmpeg"),
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.supportsOnDeviceRecognition else { throw TelegramAPI.Failure.media }
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: directory) }
        let source = directory.appendingPathComponent("input.ogg")
        let wav = directory.appendingPathComponent("speech.wav")
        try data.write(to: source, options: .withoutOverwriting)
        try Task.checkCancellation()
        let conversion = await CommandRunner.run(ffmpeg, ["-nostdin", "-v", "error", "-protocol_whitelist", "file",
            "-threads", "1", "-f", "ogg", "-c:a", "opus", "-i", source.path, "-map", "0:a:0", "-vn",
            "-t", "56", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", wav.path], timeout: 12)
        try Task.checkCancellation()
        guard conversion.status == 0, let size = try wav.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              (1000...1_770_000).contains(size) else { throw TelegramAPI.Failure.media }
        let request = SFSpeechURLRecognitionRequest(url: wav)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let stream = AsyncStream<String> { continuation in
            let job = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    continuation.yield(result.bestTranscription.formattedString)
                    continuation.finish()
                } else if error != nil { continuation.finish() }
            }
            let timer = Task {
                try? await Task.sleep(for: .seconds(65))
                if !Task.isCancelled { continuation.finish() }
            }
            continuation.onTermination = { _ in timer.cancel(); job.cancel() }
        }
        for await text in stream where !text.isEmpty { return text }
        throw TelegramAPI.Failure.media
    }
}

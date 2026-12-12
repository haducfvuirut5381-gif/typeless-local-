import AVFoundation
import Foundation

final class AudioRecorder: ObservableObject {
    @Published var isRecording = false
    @Published var audioLevels: [Float] = Array(repeating: 0.08, count: 16)
    @Published var elapsedSeconds: TimeInterval = 0

    private var audioEngine: AVAudioEngine?
    private var outputFile: AVAudioFile?
    private var converter: AVAudioConverter?
    private var currentFileURL: URL?
    private var recordingStartDate: Date?
    private var timer: Timer?
    private let fileWriteQueue = DispatchQueue(label: "TypelessLocal.AudioWriteQueue")

    static func microphoneAuthorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophoneAccess() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        default:
            return false
        }
    }

    func startRecording() throws -> URL {
        stopInternal(discard: true)

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate > 0 && inputFormat.channelCount > 0 else {
            throw NSError(
                domain: "TypelessLocal.AudioRecorder",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "未检测到可用的麦克风输入设备"]
            )
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ) else {
            throw NSError(
                domain: "TypelessLocal.AudioRecorder",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "无法初始化 16kHz 音频格式"]
            )
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(
                domain: "TypelessLocal.AudioRecorder",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "无法创建音频重采样转换器"]
            )
        }

        let tempDir = FileManager.default.temporaryDirectory
        let fileURL = tempDir.appendingPathComponent("typeless_\(UUID().uuidString).wav")

        let wavSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let audioFile = try AVAudioFile(
            forWriting: fileURL,
            settings: wavSettings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )

        self.audioEngine = engine
        self.outputFile = audioFile
        self.converter = converter
        self.currentFileURL = fileURL
        self.recordingStartDate = Date()

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self else { return }
            self.processAudioBuffer(buffer, inputFormat: inputFormat, targetFormat: targetFormat)
        }

        engine.prepare()
        try engine.start()

        DispatchQueue.main.async {
            self.isRecording = true
            self.elapsedSeconds = 0
            self.audioLevels = Array(repeating: 0.1, count: 16)
            self.timer?.invalidate()
            self.timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self = self, let start = self.recordingStartDate else { return }
                self.elapsedSeconds = Date().timeIntervalSince(start)
            }
        }

        return fileURL
    }

    func stopRecording() -> (url: URL, duration: TimeInterval)? {
        let duration = recordingStartDate.map { Date().timeIntervalSince($0) } ?? 0
        let url = currentFileURL
        stopInternal(discard: false)
        guard let finalURL = url else { return nil }
        return (finalURL, duration)
    }

    func cancelRecording() {
        stopInternal(discard: true)
    }

    private func stopInternal(discard: Bool) {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil

        fileWriteQueue.sync {
            self.outputFile = nil
            self.converter = nil
        }

        if discard, let url = currentFileURL {
            try? FileManager.default.removeItem(at: url)
        }
        currentFileURL = nil
        recordingStartDate = nil

        DispatchQueue.main.async {
            self.timer?.invalidate()
            self.timer = nil
            self.isRecording = false
            self.elapsedSeconds = 0
            self.audioLevels = Array(repeating: 0.08, count: 16)
        }
    }

    private func processAudioBuffer(
        _ buffer: AVAudioPCMBuffer,
        inputFormat: AVAudioFormat,
        targetFormat: AVAudioFormat
    ) {
        // Compute normalized RMS level for HUD waveform
        let rms = computeRMS(buffer: buffer)
        let normalized = min(max(pow(rms * 6.5, 0.72), 0.06), 1.0)
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.isRecording else { return }
            var levels = self.audioLevels
            if !levels.isEmpty {
                levels.removeFirst()
                levels.append(normalized)
                self.audioLevels = levels
            }
        }

        // Convert to 16kHz Int16 mono and write to WAV
        fileWriteQueue.async { [weak self] in
            guard let self = self,
                  let converter = self.converter,
                  let outputFile = self.outputFile else { return }

            let ratio = targetFormat.sampleRate / inputFormat.sampleRate
            let capacity = max(1, AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
            guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                return
            }

            var hasProvidedInput = false
            var error: NSError?
            let status = converter.convert(to: convertedBuffer, error: &error) { _, outStatus in
                if hasProvidedInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                hasProvidedInput = true
                outStatus.pointee = .haveData
                return buffer
            }

            if status != .error, error == nil, convertedBuffer.frameLength > 0 {
                try? outputFile.write(from: convertedBuffer)
            }
        }
    }

    private func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        let samples = channelData[0]
        var sum: Float = 0
        for i in 0..<frameLength {
            let s = samples[i]
            sum += s * s
        }
        return sqrt(sum / Float(frameLength))
    }
}

import AppKit
import AVFoundation
import Combine
import Foundation
import SwiftUI

@MainActor
final class AppState: ObservableObject {
    @Published var settings: AppSettings {
        didSet {
            settings.save()
            applySettingsToComponents(oldValue: oldValue)
        }
    }
    @Published var phase: AppPhase = .idle {
        didSet {
            updateHUDForPhase()
            onStatusIconNeedsUpdate?()
        }
    }
    @Published var history: [DictationRecord] = []
    @Published var microphoneAuthorized: Bool = false
    @Published var accessibilityAuthorized: Bool = false
    @Published var inputMonitoringAuthorized: Bool = false

    let recorder = AudioRecorder()
    let engine = EngineManager()
    let hotkeyManager = HotkeyManager()
    let textInjector = TextInjector()
    let hudController = FloatingHUDController()

    var onOpenMainWindow: (() -> Void)?
    var onStatusIconNeedsUpdate: (() -> Void)?

    private var hudDismissWorkItem: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var cancellables = Set<AnyCancellable>()

    private var historyFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("TypelessLocal", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    init() {
        self.settings = AppSettings.load()
        loadHistory()
        refreshPermissions()
        configureHotkeyManager()

        // Forward engine changes so MenuBar and MainWindow re-render smoothly
        engine.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                self?.onStatusIconNeedsUpdate?()
            }
            .store(in: &cancellables)

        recorder.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)

        hotkeyManager.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }

    func boot() {
        engine.start(settings: settings)
        hotkeyManager.start()

        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPermissions()
            }
        }
    }

    func shutdown() {
        permissionTimer?.invalidate()
        hotkeyManager.stop()
        recorder.cancelRecording()
        hudController.hide()
        engine.stop()
    }

    func refreshPermissions() {
        microphoneAuthorized = AudioRecorder.microphoneAuthorizationStatus() == .authorized
        accessibilityAuthorized = HotkeyManager.isAccessibilityTrusted(prompt: false)
        inputMonitoringAuthorized = HotkeyManager.isInputMonitoringGranted()
    }

    func requestMicrophonePermission() {
        Task {
            let granted = await AudioRecorder.requestMicrophoneAccess()
            self.microphoneAuthorized = granted
            if !granted {
                openPrivacySettings(anchor: "Privacy_Microphone")
            }
        }
    }

    func requestAccessibilityPermission() {
        let trusted = HotkeyManager.isAccessibilityTrusted(prompt: true)
        accessibilityAuthorized = trusted
        if !trusted {
            openPrivacySettings(anchor: "Privacy_Accessibility")
        }
    }

    func requestInputMonitoringPermission() {
        let granted = HotkeyManager.requestInputMonitoring()
        inputMonitoringAuthorized = granted
        if !granted {
            openPrivacySettings(anchor: "Privacy_ListenEvent")
        }
    }

    func openPrivacySettings(anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func configureHotkeyManager() {
        hotkeyManager.hotkey = settings.hotkey
        hotkeyManager.triggerMode = settings.triggerMode

        hotkeyManager.isCurrentlyRecording = { [weak self] in
            guard let self = self else { return false }
            if case .recording = self.phase { return true }
            return false
        }

        hotkeyManager.onStartRecording = { [weak self] in
            self?.startDictation()
        }

        hotkeyManager.onStopRecording = { [weak self] in
            self?.stopAndTranscribe()
        }

        hotkeyManager.onCancelRecording = { [weak self] in
            self?.cancelRecording()
        }
    }

    private func applySettingsToComponents(oldValue: AppSettings) {
        hotkeyManager.hotkey = settings.hotkey
        hotkeyManager.triggerMode = settings.triggerMode

        let modelOrMirrorChanged =
            oldValue.asrModel != settings.asrModel ||
            oldValue.polishModel != settings.polishModel ||
            oldValue.useHFMirror != settings.useHFMirror

        if modelOrMirrorChanged {
            Task {
                await engine.syncConfig(settings: settings)
                await engine.triggerPreload(includePolish: settings.polishEnabled)
            }
        } else if !oldValue.polishEnabled && settings.polishEnabled && engine.health?.polishLoaded == false {
            Task {
                await engine.triggerPreload(includePolish: true)
            }
        }
    }

    // MARK: - Dictation Flow

    func toggleManualDictation() {
        if case .recording = phase {
            stopAndTranscribe()
        } else if !phase.isBusy {
            startDictation()
        }
    }

    func startDictation() {
        guard !phase.isBusy else { return }
        hudDismissWorkItem?.cancel()

        // Fast synchronous start when microphone is already authorized (avoids async race on quick taps)
        if AudioRecorder.microphoneAuthorizationStatus() == .authorized {
            self.microphoneAuthorized = true
            startRecordingNow()
            return
        }

        Task {
            let granted = await AudioRecorder.requestMicrophoneAccess()
            self.microphoneAuthorized = granted
            guard granted else {
                self.showTransientError("请先在系统设置中授予麦克风权限")
                return
            }
            self.startRecordingNow()
        }
    }

    private func startRecordingNow() {
        if !self.engine.isConnected {
            self.engine.start(settings: self.settings)
            self.showTransientError("本地推理引擎正在启动，请稍候几秒再试")
            return
        }

        do {
            _ = try self.recorder.startRecording()
            self.playFeedbackSound("Tink")
            self.phase = .recording(startDate: Date())
            self.engine.appendLog("开始录音 (\(settings.hotkey.shortBadge))")
        } catch {
            self.showTransientError("无法启动录音：\(error.localizedDescription)")
        }
    }

    func cancelRecording() {
        guard case .recording = phase else { return }
        recorder.cancelRecording()
        playFeedbackSound("Basso")
        phase = .idle
    }

    func stopAndTranscribe() {
        guard case .recording = phase else { return }
        guard let result = recorder.stopRecording() else {
            phase = .idle
            return
        }

        let audioURL = result.url
        let duration = result.duration

        // Ignore accidental taps shorter than 0.25s
        if duration < 0.25 {
            try? FileManager.default.removeItem(at: audioURL)
            phase = .idle
            return
        }

        playFeedbackSound("Pop")
        phase = .transcribing

        let currentSettings = self.settings
        Task {
            defer {
                try? FileManager.default.removeItem(at: audioURL)
            }

            do {
                // If polish is enabled, transition HUD status smoothly after a short beat if still processing
                let response = try await engine.transcribe(audioURL: audioURL, settings: currentSettings)
                let finalText = response.text.trimmingCharacters(in: .whitespacesAndNewlines)

                guard !finalText.isEmpty else {
                    self.showTransientError("未检测到清晰语音")
                    return
                }

                let autoPasted = self.textInjector.insertText(
                    finalText,
                    autoPaste: currentSettings.autoPaste,
                    restoreClipboard: currentSettings.restoreClipboard
                )

                let record = DictationRecord(
                    id: UUID(),
                    timestamp: Date(),
                    rawText: response.rawText,
                    finalText: finalText,
                    language: response.language,
                    wasPolished: response.wasPolished,
                    polishStyle: currentSettings.polishStyle.rawValue,
                    audioDurationSec: response.audioDurationSec,
                    asrMs: response.asrMs,
                    polishMs: response.polishMs
                )
                self.addHistoryRecord(record)

                self.phase = .completed(preview: finalText, autoPasted: autoPasted)
                self.scheduleHUDDismiss(after: 1.9)
            } catch {
                self.showTransientError("转写失败：\(error.localizedDescription)")
            }
        }
    }

    func repolishRecord(_ record: DictationRecord, style: PolishStyle) async {
        do {
            let result = try await engine.polishText(
                text: record.rawText,
                style: style,
                hotwords: settings.hotwords
            )
            if let index = history.firstIndex(where: { $0.id == record.id }) {
                let updated = DictationRecord(
                    id: record.id,
                    timestamp: record.timestamp,
                    rawText: record.rawText,
                    finalText: result.text,
                    language: record.language,
                    wasPolished: true,
                    polishStyle: style.rawValue,
                    audioDurationSec: record.audioDurationSec,
                    asrMs: record.asrMs,
                    polishMs: result.ms
                )
                history[index] = updated
                saveHistory()
            }
        } catch {
            showTransientError("重新润色失败：\(error.localizedDescription)")
        }
    }

    func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    // MARK: - History Persistence

    func addHistoryRecord(_ record: DictationRecord) {
        history.insert(record, at: 0)
        if history.count > 200 {
            history.removeLast(history.count - 200)
        }
        saveHistory()
    }

    func deleteHistoryRecord(_ id: UUID) {
        history.removeAll { $0.id == id }
        saveHistory()
    }

    func clearHistory() {
        history.removeAll()
        saveHistory()
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyFileURL),
              let decoded = try? JSONDecoder().decode([DictationRecord].self, from: data) else {
            return
        }
        self.history = decoded
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: historyFileURL, options: .atomic)
        }
    }

    // MARK: - HUD & Sound Helpers

    private func updateHUDForPhase() {
        switch phase {
        case .idle:
            hudController.hide()
        case .recording, .transcribing, .polishing, .completed, .error:
            hudController.show(content: FloatingHUDView(appState: self, recorder: recorder))
        }
    }

    private func showTransientError(_ message: String) {
        phase = .error(message: message)
        scheduleHUDDismiss(after: 3.0)
    }

    private func scheduleHUDDismiss(after seconds: Double) {
        hudDismissWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if !self.phase.isBusy {
                self.phase = .idle
            }
        }
        hudDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func playFeedbackSound(_ name: String) {
        guard settings.soundFeedback else { return }
        if let sound = NSSound(named: NSSound.Name(name)) {
            sound.volume = 0.35
            sound.play()
        }
    }
}

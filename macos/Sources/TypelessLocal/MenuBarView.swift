import AppKit
import SwiftUI

struct MenuBarView: View {
    @ObservedObject var appState: AppState
    @State private var copiedId: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            Divider()

            statusCard

            quickControlsSection

            if !appState.history.isEmpty {
                Divider()
                recentHistorySection
            }

            Divider()

            footerActions
        }
        .padding(14)
        .frame(width: 336)
    }

    private var headerSection: some View {
        HStack {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.14, green: 0.13, blue: 0.16), Color(red: 0.06, green: 0.05, blue: 0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 26, height: 26)
                    Text("T✦")
                        .font(.system(size: 12, weight: .heavy, design: .rounded))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color(red: 1.0, green: 0.38, blue: 0.28), Color(red: 1.0, green: 0.80, blue: 0.30)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Typeless Local")
                        .font(.system(size: 14, weight: .semibold))
                    Text("纯本地离线 · 中英语音输入")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                appState.toggleManualDictation()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 11))
                    Text(isRecording ? "停止" : "录音")
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .buttonStyle(.borderedProminent)
            .tint(isRecording ? .red : .blue)
            .disabled(isTranscribing)
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(engineStatusColor)
                    .frame(width: 8, height: 8)
                Text(engineStatusTitle)
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(appState.settings.hotkey.shortBadge)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
            }

            if let msg = appState.engine.health?.loadingMessage, !msg.isEmpty {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            let hotkeyReady = appState.settings.hotkey.isCarbonCombo || appState.hotkeyManager.isGlobalTapActive
            if !appState.microphoneAuthorized || !appState.accessibilityAuthorized || !hotkeyReady {
                HStack(spacing: 6) {
                    if !appState.microphoneAuthorized {
                        Button("授予麦克风") {
                            appState.requestMicrophonePermission()
                        }
                        .font(.system(size: 11))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if !appState.accessibilityAuthorized {
                        Button("开启辅助功能") {
                            appState.requestAccessibilityPermission()
                        }
                        .font(.system(size: 11))
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if !hotkeyReady {
                        Button("全局热键未激活·排查") {
                            appState.onOpenMainWindow?()
                        }
                        .font(.system(size: 11))
                        .buttonStyle(.bordered)
                        .tint(.orange)
                        .controlSize(.small)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var quickControlsSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("语言模式", systemImage: "globe")
                    .font(.system(size: 12))
                Spacer()
                Picker("", selection: $appState.settings.languageMode) {
                    ForEach(LanguageMode.allCases) { mode in
                        Text(mode.shortName).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 182)
            }

            Toggle(isOn: $appState.settings.polishEnabled) {
                Label("本地 AI 智能润色（去口癖/加标点）", systemImage: "sparkles")
                    .font(.system(size: 12))
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            if appState.settings.polishEnabled {
                HStack {
                    Text("润色风格")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $appState.settings.polishStyle) {
                        ForEach(PolishStyle.allCases) { style in
                            Text(style.shortName).tag(style)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 192)
                }
            }
        }
    }

    private var recentHistorySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("最近转写（点击复制）")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全部记录") {
                    appState.onOpenMainWindow?()
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
            }

            ForEach(appState.history.prefix(3)) { record in
                Button {
                    appState.copyToClipboard(record.finalText)
                    copiedId = record.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        if copiedId == record.id { copiedId = nil }
                    }
                } label: {
                    HStack(alignment: .top, spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.finalText)
                                .font(.system(size: 12))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            HStack(spacing: 6) {
                                Text(record.timestamp, style: .time)
                                Text("· \(record.totalMs)ms")
                                if record.wasPolished {
                                    Text("· 已润色")
                                        .foregroundStyle(.purple)
                                }
                            }
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: copiedId == record.id ? "checkmark.circle.fill" : "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(copiedId == record.id ? .green : .secondary)
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var footerActions: some View {
        HStack {
            Button {
                appState.onOpenMainWindow?()
            } label: {
                Label("设置与历史...", systemImage: "slider.horizontal.3")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Spacer()

            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
    }

    private var isRecording: Bool {
        if case .recording = appState.phase { return true }
        return false
    }

    private var isTranscribing: Bool {
        switch appState.phase {
        case .transcribing, .polishing: return true
        default: return false
        }
    }

    private var engineStatusColor: Color {
        guard appState.engine.isConnected, let health = appState.engine.health else {
            return .orange
        }
        switch health.loadingState {
        case "ready": return .green
        case "error": return .red
        default: return .yellow
        }
    }

    private var engineStatusTitle: String {
        guard appState.engine.isConnected, let health = appState.engine.health else {
            return appState.engine.isStarting ? "正在启动本地引擎..." : "引擎未连接"
        }
        if health.asrLoaded {
            return health.polishLoaded ? "本地引擎已就绪（识别 + 润色）" : "本地语音识别已就绪"
        }
        switch health.loadingState {
        case "loading_asr", "loading_polish": return "正在准备离线模型..."
        case "error": return "模型加载出错"
        default: return "本地引擎已连接"
        }
    }
}

import AppKit
import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case history = "历史记录"
    case dictionary = "个人词库"
    case models = "本地模型"
    case shortcuts = "快捷键与权限"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .history: return "clock.arrow.circlepath"
        case .dictionary: return "text.book.closed"
        case .models: return "cpu"
        case .shortcuts: return "keyboard"
        }
    }
}

struct MainWindowView: View {
    @ObservedObject var appState: AppState
    @State private var selectedTab: MainTab = .shortcuts

    init(appState: AppState) {
        self.appState = appState
        let hotkeyReady = appState.settings.hotkey.isCarbonCombo || appState.hotkeyManager.isGlobalTapActive
        let ready = appState.microphoneAuthorized && hotkeyReady
        _selectedTab = State(initialValue: ready ? .history : .shortcuts)
    }

    var body: some View {
        NavigationSplitView {
            List(MainTab.allCases, selection: $selectedTab) { tab in
                Label(tab.rawValue, systemImage: tab.icon)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
        } detail: {
            Group {
                switch selectedTab {
                case .history:
                    HistoryTabView(appState: appState)
                case .dictionary:
                    DictionaryTabView(appState: appState)
                case .models:
                    ModelsTabView(appState: appState)
                case .shortcuts:
                    ShortcutsPermissionsTabView(appState: appState)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 540)
    }
}

// MARK: - History Tab

private struct HistoryTabView: View {
    @ObservedObject var appState: AppState
    @State private var searchText = ""
    @State private var showRawDiff = false
    @State private var copiedId: UUID?
    @State private var repolishingId: UUID?

    private var filteredRecords: [DictationRecord] {
        if searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            return appState.history
        }
        let q = searchText.lowercased()
        return appState.history.filter {
            $0.finalText.lowercased().contains(q) || $0.rawText.lowercased().contains(q)
        }
    }

    private var isRecording: Bool {
        if case .recording = appState.phase { return true }
        return false
    }

    private var isProcessing: Bool {
        switch appState.phase {
        case .transcribing, .polishing: return true
        default: return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar header
            HStack(spacing: 10) {
                Text("转写历史")
                    .font(.title2.bold())

                Button {
                    appState.toggleManualDictation()
                } label: {
                    Label(isRecording ? "停止并转写" : "开始录音", systemImage: isRecording ? "stop.fill" : "mic.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(isRecording ? .red : .blue)
                .disabled(isProcessing)

                Text("全局热键：\(appState.settings.hotkey.shortBadge)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())

                Spacer()

                Toggle("对比原话", isOn: $showRawDiff)
                    .toggleStyle(.checkbox)

                TextField("搜索...", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 150)

                if !appState.history.isEmpty {
                    Button("清空") {
                        appState.clearHistory()
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)

            Divider()

            if filteredRecords.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.and.mic")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary.opacity(0.6))
                    Text("还没有转写记录")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("按住「\(appState.settings.hotkey.displayName)」开始说话，松开后文字会自动输入到当前光标处。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)

                    Button {
                        appState.toggleManualDictation()
                    } label: {
                        Label("现在试录一段", systemImage: "mic.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(filteredRecords) { record in
                            recordCard(record)
                        }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func recordCard(_ record: DictationRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text(record.timestamp.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                badge(record.language, color: .blue)

                if record.wasPolished {
                    badge("已润色", color: .purple)
                } else {
                    badge("逐字原文", color: .gray)
                }

                Text(String(format: "%.1fs 音频 · 识别 %dms · 润色 %dms", record.audioDurationSec, record.asrMs, record.polishMs))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer()

                if repolishingId == record.id {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Menu {
                        ForEach(PolishStyle.allCases) { style in
                            Button("用「\(style.shortName)」重新润色") {
                                repolishingId = record.id
                                Task {
                                    await appState.repolishRecord(record, style: style)
                                    repolishingId = nil
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "sparkles")
                            .font(.caption)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("重新润色")
                }

                Button {
                    appState.copyToClipboard(record.finalText)
                    copiedId = record.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                        if copiedId == record.id { copiedId = nil }
                    }
                } label: {
                    Label(copiedId == record.id ? "已复制" : "复制", systemImage: copiedId == record.id ? "checkmark" : "doc.on.doc")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(role: .destructive) {
                    appState.deleteHistoryRecord(record.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            Text(record.finalText)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            if showRawDiff && record.wasPolished && record.rawText != record.finalText {
                VStack(alignment: .leading, spacing: 2) {
                    Text("原始识别：")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                    Text(record.rawText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}

// MARK: - Dictionary Tab

private struct DictionaryTabView: View {
    @ObservedObject var appState: AppState
    @State private var newWord = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("个人专有词库（热词）")
                    .font(.title2.bold())
                Text("添加常用英文术语、人名、项目名或品牌名。它们会被注入 Qwen3-ASR 上下文和本地润色模型，显著提高中英混说时的拼写准确度。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                TextField("输入词条，可用逗号一次添加多个，如：Kubernetes, Cursor, 张三", text: $newWord)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addWords() }

                Button("添加") {
                    addWords()
                }
                .buttonStyle(.borderedProminent)
                .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }

            if appState.settings.hotwords.isEmpty {
                Text("暂无词条")
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], alignment: .leading, spacing: 8) {
                        ForEach(appState.settings.hotwords, id: \.self) { word in
                            HStack(spacing: 6) {
                                Text(word)
                                    .font(.callout)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Button {
                                    appState.settings.hotwords.removeAll { $0 == word }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                            )
                        }
                    }
                }
            }

            Spacer()
        }
        .padding(20)
    }

    private func addWords() {
        let parts = newWord
            .replacingOccurrences(of: "，", with: ",")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for word in parts where !appState.settings.hotwords.contains(word) {
            appState.settings.hotwords.append(word)
        }
        newWord = ""
    }
}

// MARK: - Models & Polish Tab

private struct ModelsTabView: View {
    @ObservedObject var appState: AppState
    @State private var showLogs = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("本地离线模型（Apple Silicon MLX 加速）")
                    .font(.title2.bold())

                // Live status box
                GroupBox("当前引擎状态") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Circle()
                                .fill(appState.engine.isConnected ? (appState.engine.health?.asrLoaded == true ? .green : .yellow) : .orange)
                                .frame(width: 9, height: 9)
                            Text(appState.engine.health?.loadingMessage ?? (appState.engine.isStarting ? "正在启动本地服务..." : "未连接"))
                                .font(.callout.weight(.medium))
                            Spacer()
                            Button("预加载/下载模型") {
                                Task {
                                    await appState.engine.syncConfig(settings: appState.settings)
                                    await appState.engine.triggerPreload(includePolish: appState.settings.polishEnabled)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!appState.engine.isConnected)

                            Button("重启引擎") {
                                appState.engine.restart(settings: appState.settings)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if let h = appState.engine.health {
                            HStack(spacing: 16) {
                                Label(h.asrLoaded ? "语音识别已就绪" : "语音识别未加载", systemImage: h.asrLoaded ? "checkmark.circle.fill" : "circle.dashed")
                                    .foregroundStyle(h.asrLoaded ? .green : .secondary)
                                Label(h.polishLoaded ? "AI 润色已就绪" : "AI 润色未加载", systemImage: h.polishLoaded ? "checkmark.circle.fill" : "circle.dashed")
                                    .foregroundStyle(h.polishLoaded ? .purple : .secondary)
                            }
                            .font(.caption)
                        }
                    }
                    .padding(6)
                }

                GroupBox("语音识别模型 (ASR)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("识别模型", selection: $appState.settings.asrModel) {
                            ForEach(LocalModelCatalog.asrModels) { m in
                                Text("\(m.name)  [\(m.sizeHint)]").tag(m.id)
                            }
                        }

                        if let selected = LocalModelCatalog.asrModels.first(where: { $0.id == appState.settings.asrModel }) {
                            Text(selected.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Picker("默认语言", selection: $appState.settings.languageMode) {
                            ForEach(LanguageMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("本地 AI 文字润色 (LLM)") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("启用本地智能润色（去除“嗯/呃/um”口癖、补标点、修正口误）", isOn: $appState.settings.polishEnabled)

                        Picker("润色风格", selection: $appState.settings.polishStyle) {
                            ForEach(PolishStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .disabled(!appState.settings.polishEnabled)

                        Picker("润色模型", selection: $appState.settings.polishModel) {
                            ForEach(LocalModelCatalog.polishModels) { m in
                                Text("\(m.name)  [\(m.sizeHint)]").tag(m.id)
                            }
                        }
                        .disabled(!appState.settings.polishEnabled)

                        if let selected = LocalModelCatalog.polishModels.first(where: { $0.id == appState.settings.polishModel }) {
                            Text(selected.note)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }

                GroupBox("首次下载加速") {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("使用国内高速镜像下载模型（ModelScope 魔搭，推荐）", isOn: $appState.settings.useHFMirror)
                        Text("模型仅首次使用时下载一次并缓存到本地（~/.cache/typeless-local/models），下载完成后全程 100% 离线运行。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(6)
                }

                DisclosureGroup("引擎运行日志 (\(appState.engine.logs.count) 条)", isExpanded: $showLogs) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(appState.engine.logs.enumerated()), id: \.offset) { _, line in
                                Text(line)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(8)
                    }
                    .frame(height: 160)
                    .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(20)
        }
    }
}

// MARK: - Shortcuts & Permissions Tab

private struct ShortcutsPermissionsTabView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("快捷键、行为与系统权限")
                    .font(.title2.bold())

                GroupBox("全局触发快捷键") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            let isReady = appState.settings.hotkey.isCarbonCombo || appState.hotkeyManager.isGlobalTapActive
                            Circle()
                                .fill(isReady ? Color.green : Color.orange)
                                .frame(width: 9, height: 9)
                            Text(
                                appState.settings.hotkey.isCarbonCombo
                                    ? "全局快捷键「\(appState.settings.hotkey.shortBadge)」已激活（任意 App 按住说话，松开即转写）"
                                    : (appState.hotkeyManager.isGlobalTapActive
                                        ? "全局快捷键监听已激活（可在任意 App 中按住说话并自动上屏）"
                                        : "单独修饰键需开启下方「输入监控」；也可随时按「⌥ + S」全局录音")
                            )
                            .font(.callout.weight(.medium))
                            Spacer()
                            Button("重新检测") {
                                appState.refreshPermissions()
                                appState.hotkeyManager.start()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(8)
                        .background(
                            ((appState.settings.hotkey.isCarbonCombo || appState.hotkeyManager.isGlobalTapActive) ? Color.green : Color.orange).opacity(0.1),
                            in: RoundedRectangle(cornerRadius: 6)
                        )

                        Picker("语音快捷键", selection: $appState.settings.hotkey) {
                            ForEach(HotkeyOption.allCases) { opt in
                                Text(opt.displayName).tag(opt)
                            }
                        }

                        Picker("触发方式", selection: $appState.settings.triggerMode) {
                            ForEach(TriggerMode.allCases) { mode in
                                Text(mode.displayName).tag(mode)
                            }
                        }

                        HStack {
                            Text("录音过程中按 Esc 键可随时取消本次录音。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if !appState.hotkeyManager.lastEventDebug.isEmpty {
                                Text("实时检测：\(appState.hotkeyManager.lastEventDebug)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                    .padding(6)
                }

                GroupBox("输出与反馈") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("转写完成后自动上屏到当前输入框（自动粘贴）", isOn: $appState.settings.autoPaste)
                        Toggle("自动上屏后恢复原有剪贴板内容", isOn: $appState.settings.restoreClipboard)
                            .disabled(!appState.settings.autoPaste)
                        Toggle("开始/结束录音时播放轻提示音", isOn: $appState.settings.soundFeedback)
                    }
                    .padding(6)
                }

                GroupBox("macOS 隐私与权限状态") {
                    VStack(alignment: .leading, spacing: 12) {
                        permissionRow(
                            title: "麦克风权限",
                            detail: "用于采集语音进行本地识别（音频仅在本机处理）",
                            granted: appState.microphoneAuthorized,
                            actionTitle: "申请 / 打开设置"
                        ) {
                            appState.requestMicrophonePermission()
                        }

                        Divider()

                        permissionRow(
                            title: "辅助功能权限（Accessibility）",
                            detail: "用于监听全局快捷键（如右 ⌥）并将文字自动输入到任意 App 光标处",
                            granted: appState.accessibilityAuthorized,
                            actionTitle: "前往开启"
                        ) {
                            appState.requestAccessibilityPermission()
                        }

                        Divider()

                        permissionRow(
                            title: "输入监控权限（Input Monitoring）",
                            detail: "macOS 高版本监听全局修饰键（右 ⌥ / Fn）需同时允许输入监控",
                            granted: appState.inputMonitoringAuthorized,
                            actionTitle: "前往开启"
                        ) {
                            appState.requestInputMonitoringPermission()
                        }

                        if !appState.hotkeyManager.isGlobalTapActive {
                            Text("提示：如果系统设置里已经勾选过 TypelessLocal 但全局快捷键仍未生效（例如更新了新版 App），请先将该开关关闭再重新打开，或点“−”移除后重新添加桌面的 TypelessLocal.app。")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
    }

    private func permissionRow(
        title: String,
        detail: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .font(.title3)
                .foregroundStyle(granted ? .green : .orange)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Text(granted ? "已授权" : "未授权")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(granted ? .green : .orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background((granted ? Color.green : Color.orange).opacity(0.15), in: Capsule())
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !granted {
                Button(actionTitle, action: action)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
    }
}

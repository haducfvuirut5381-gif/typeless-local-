import AppKit
import SwiftUI

final class NonActivatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class FloatingHUDController {
    private var panel: NonActivatingHUDPanel?
    private var hostingView: NSHostingView<AnyView>?

    func show<Content: View>(content: Content) {
        if panel == nil {
            let p = NonActivatingHUDPanel(
                contentRect: NSRect(x: 0, y: 0, width: 340, height: 64),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isFloatingPanel = true
            p.level = .statusBar
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            p.backgroundColor = .clear
            p.isOpaque = false
            p.hasShadow = true
            p.hidesOnDeactivate = false
            p.ignoresMouseEvents = false

            let host = NSHostingView(rootView: AnyView(content))
            host.translatesAutoresizingMaskIntoConstraints = false
            p.contentView = host
            self.panel = p
            self.hostingView = host
        } else {
            hostingView?.rootView = AnyView(content)
        }

        positionBottomCenter()
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func positionBottomCenter() {
        guard let panel = panel else { return }
        let mouseLocation = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) ?? NSScreen.main
        guard let targetScreen = screen else { return }

        let visible = targetScreen.visibleFrame
        let size = hostingView?.fittingSize ?? NSSize(width: 340, height: 60)
        let width = max(250, min(size.width, 520))
        let height = max(52, min(size.height, 92))

        let x = visible.midX - width / 2
        let y = visible.minY + 34
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
    }
}

struct FloatingHUDView: View {
    @ObservedObject var appState: AppState
    @ObservedObject var recorder: AudioRecorder

    var body: some View {
        HStack(spacing: 12) {
            switch appState.phase {
            case .recording:
                recordingContent
            case .transcribing:
                processingContent(
                    icon: "waveform.and.magnifyingglass",
                    tint: .cyan,
                    title: "本地识别中...",
                    subtitle: appState.settings.languageMode.shortName
                )
            case .polishing:
                processingContent(
                    icon: "sparkles",
                    tint: .purple,
                    title: "AI 润色中...",
                    subtitle: appState.settings.polishStyle.shortName
                )
            case .completed(let preview, let autoPasted):
                completedContent(preview: preview, autoPasted: autoPasted)
            case .error(let message):
                errorContent(message: message)
            case .idle:
                EmptyView()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule()
                        .fill(Color.black.opacity(0.62))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(borderGradient, lineWidth: 1)
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 18, x: 0, y: 8)
        .fixedSize()
        .padding(8)
    }

    private var borderGradient: LinearGradient {
        switch appState.phase {
        case .recording:
            return LinearGradient(colors: [.red.opacity(0.85), .orange.opacity(0.5)], startPoint: .leading, endPoint: .trailing)
        case .transcribing:
            return LinearGradient(colors: [.cyan.opacity(0.8), .blue.opacity(0.5)], startPoint: .leading, endPoint: .trailing)
        case .polishing:
            return LinearGradient(colors: [.purple.opacity(0.85), .pink.opacity(0.5)], startPoint: .leading, endPoint: .trailing)
        case .completed:
            return LinearGradient(colors: [.green.opacity(0.8), .mint.opacity(0.5)], startPoint: .leading, endPoint: .trailing)
        case .error:
            return LinearGradient(colors: [.orange.opacity(0.85), .red.opacity(0.6)], startPoint: .leading, endPoint: .trailing)
        case .idle:
            return LinearGradient(colors: [.white.opacity(0.2)], startPoint: .leading, endPoint: .trailing)
        }
    }

    private var recordingContent: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color.red.opacity(0.28))
                    .frame(width: 24, height: 24)
                Circle()
                    .fill(Color.red)
                    .frame(width: 10, height: 10)
            }

            // Live 16-bar audio waveform
            HStack(alignment: .center, spacing: 2.5) {
                ForEach(Array(recorder.audioLevels.enumerated()), id: \.offset) { _, level in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(
                            LinearGradient(
                                colors: [Color.white, Color.white.opacity(0.65)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 3, height: max(5, CGFloat(level) * 26))
                        .animation(.easeOut(duration: 0.08), value: level)
                }
            }
            .frame(height: 28)

            VStack(alignment: .leading, spacing: 1) {
                Text(formatDuration(recorder.elapsedSeconds))
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white)
                Text("松开或再按 \(appState.settings.hotkey.shortBadge) 转写 · Esc取消")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.68))
            }

            Button {
                appState.stopAndTranscribe()
            } label: {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.green)
            }
            .buttonStyle(.plain)
            .help("停止并转写")

            Button {
                appState.cancelRecording()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .buttonStyle(.plain)
            .help("取消录音 (Esc)")
        }
    }

    private func processingContent(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(tint)

            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
    }

    private func completedContent(preview: String, autoPasted: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: autoPasted ? "checkmark.circle.fill" : "doc.on.clipboard.fill")
                .font(.system(size: 16))
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 1) {
                Text(preview)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 320, alignment: .leading)
                Text(autoPasted ? "已自动输入" : "已复制到剪贴板（开启辅助功能可自动上屏）")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
    }

    private func errorContent(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(.orange)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(2)
                .frame(maxWidth: 340, alignment: .leading)
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

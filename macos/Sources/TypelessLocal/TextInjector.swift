import AppKit
import ApplicationServices
import Foundation

final class TextInjector {
    private struct ClipboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
    }

    /// Inserts `text` into the currently focused macOS application via clipboard + synthetic Cmd+V.
    /// Returns `true` if auto-paste was triggered, or `false` if only copied to clipboard.
    @discardableResult
    func insertText(_ text: String, autoPaste: Bool, restoreClipboard: Bool) -> Bool {
        let pasteboard = NSPasteboard.general
        let previousSnapshot = (autoPaste && restoreClipboard) ? capturePasteboard(pasteboard) : nil

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        guard autoPaste, HotkeyManager.isAccessibilityTrusted(prompt: false) else {
            return false
        }

        // Small delay so the pasteboard write settles before Cmd+V reaches the frontmost app
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
            self.sendCommandV()

            if let snapshot = previousSnapshot {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if pasteboard.changeCount == injectedChangeCount {
                        self.restorePasteboard(pasteboard, snapshot: snapshot)
                    }
                }
            }
        }
        return true
    }

    private func sendCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKeyCode: CGKeyCode = 9 // 'v' on US/standard macOS layout

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        keyDown?.flags = .maskCommand

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private func capturePasteboard(_ pasteboard: NSPasteboard) -> ClipboardSnapshot {
        var captured: [[NSPasteboard.PasteboardType: Data]] = []
        for item in pasteboard.pasteboardItems ?? [] {
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            if !dict.isEmpty {
                captured.append(dict)
            }
        }
        return ClipboardSnapshot(items: captured)
    }

    private func restorePasteboard(_ pasteboard: NSPasteboard, snapshot: ClipboardSnapshot) {
        pasteboard.clearContents()
        guard !snapshot.items.isEmpty else { return }
        let objects: [NSPasteboardItem] = snapshot.items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(objects)
    }
}

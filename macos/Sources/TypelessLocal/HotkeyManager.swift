import AppKit
import ApplicationServices
import Carbon
import Foundation

final class HotkeyManager: ObservableObject {
    @Published var isGlobalTapActive: Bool = false
    @Published var lastEventDebug: String = ""

    var hotkey: HotkeyOption = .optionS {
        didSet {
            if oldValue != hotkey {
                registerCarbonHotkeyIfNeeded()
            }
        }
    }
    var triggerMode: TriggerMode = .holdToTalk

    var onStartRecording: (() -> Void)?
    var onStopRecording: (() -> Void)?
    var onCancelRecording: (() -> Void)?
    var isCurrentlyRecording: (() -> Bool)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var carbonHotKeyRef: EventHotKeyRef?
    private var carbonEventHandler: EventHandlerRef?

    private var isKeyPressed = false
    private var pressStartTime: Date?
    private var retryTimer: Timer?

    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func isInputMonitoringGranted() -> Bool {
        CGPreflightListenEventAccess()
    }

    @discardableResult
    static func requestInputMonitoring() -> Bool {
        CGRequestListenEventAccess()
    }

    func start() {
        stop()
        if installEventTap() {
            updateTapState(true)
        } else {
            updateTapState(false)
            installFallbackMonitors()
        }
        registerCarbonHotkeyIfNeeded()

        // Periodically check if permissions were granted and upgrade to CGEventTap
        retryTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if self.eventTap == nil {
                if self.installEventTap() {
                    self.removeFallbackMonitors()
                    self.updateTapState(true)
                    self.registerCarbonHotkeyIfNeeded()
                } else {
                    self.updateTapState(false)
                }
            } else if let tap = self.eventTap, !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
    }

    func stop() {
        retryTimer?.invalidate()
        retryTimer = nil
        removeEventTap()
        removeFallbackMonitors()
        unregisterCarbonHotkey()
        isKeyPressed = false
        updateTapState(false)
    }

    private func updateTapState(_ active: Bool) {
        DispatchQueue.main.async { [weak self] in
            if self?.isGlobalTapActive != active {
                self?.isGlobalTapActive = active
            }
        }
    }

    private func installEventTap() -> Bool {
        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon = refcon else {
                return Unmanaged.passUnretained(event)
            }
            let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = manager.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }
            manager.handleCGEvent(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        // Prefer .defaultTap first: works with Accessibility permission alone (no separate Input Monitoring needed).
        // Fall back to .listenOnly if Input Monitoring is granted instead.
        let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) ?? CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        )

        guard let createdTap = tap else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, createdTap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: createdTap, enable: true)
        self.eventTap = createdTap
        self.runLoopSource = source
        return true
    }

    private func removeEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    private func installFallbackMonitors() {
        removeFallbackMonitors()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown, .keyUp]
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleNSEvent(event)
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleNSEvent(event)
            return event
        }
    }

    private func removeFallbackMonitors() {
        if let gm = globalMonitor {
            NSEvent.removeMonitor(gm)
            globalMonitor = nil
        }
        if let lm = localMonitor {
            NSEvent.removeMonitor(lm)
            localMonitor = nil
        }
    }

    // MARK: - Carbon HotKey (works globally across all apps even without Input Monitoring)

    private func carbonKeySpec(for option: HotkeyOption) -> (keyCode: UInt32, modifiers: UInt32) {
        switch option {
        case .optionS:
            return (UInt32(kVK_ANSI_S), UInt32(optionKey))
        case .optionD:
            return (UInt32(kVK_ANSI_D), UInt32(optionKey))
        case .controlShiftSpace:
            return (UInt32(kVK_Space), UInt32(controlKey | shiftKey))
        default:
            // Conflict-free fallback when bare modifier (Right Option / Fn) isn't authorized yet
            return (UInt32(kVK_ANSI_S), UInt32(optionKey))
        }
    }

    private func registerCarbonHotkeyIfNeeded() {
        unregisterCarbonHotkey()
        // Always register Carbon global hotkey for combo shortcuts (Option+S / Option+D / Ctrl+Shift+Space),
        // or as an always-ready fallback while bare modifier keys wait for Input Monitoring.
        guard hotkey.isCarbonCombo || eventTap == nil else { return }

        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            )
        ]
        let userData = Unmanaged.passUnretained(self).toOpaque()
        let target = GetEventDispatcherTarget()
        let status = InstallEventHandler(
            target,
            { _, eventRef, userData in
                guard let userData = userData, let eventRef = eventRef else { return noErr }
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let kind = GetEventKind(eventRef)

                if kind == UInt32(kEventHotKeyPressed) {
                    DispatchQueue.main.async {
                        manager.lastEventDebug = "收到全局热键按下 (\(manager.hotkey.shortBadge))"
                    }
                    if manager.hotkey.isCarbonCombo {
                        manager.handleTriggerTransition(pressed: true)
                    } else {
                        // Fallback toggle mode when bare Right Option isn't authorized yet
                        DispatchQueue.main.async {
                            if manager.isCurrentlyRecording?() == true {
                                manager.onStopRecording?()
                            } else {
                                manager.onStartRecording?()
                            }
                        }
                    }
                } else if kind == UInt32(kEventHotKeyReleased) {
                    DispatchQueue.main.async {
                        manager.lastEventDebug = "收到全局热键松开 (\(manager.hotkey.shortBadge))"
                    }
                    if manager.hotkey.isCarbonCombo {
                        manager.handleTriggerTransition(pressed: false)
                    }
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            userData,
            &carbonEventHandler
        )
        guard status == noErr else { return }

        let spec = carbonKeySpec(for: hotkey)
        let hotKeyID = EventHotKeyID(signature: 0x54504C53, id: 1) // 'TPLS'
        let regStatus = RegisterEventHotKey(
            spec.keyCode,
            spec.modifiers,
            hotKeyID,
            target,
            0,
            &carbonHotKeyRef
        )
        DispatchQueue.main.async { [weak self] in
            self?.lastEventDebug = regStatus == noErr ? "全局热键已注册 (\(self?.hotkey.shortBadge ?? ""))" : "热键注册失败 code=\(regStatus)"
        }
    }

    private func unregisterCarbonHotkey() {
        if let ref = carbonHotKeyRef {
            UnregisterEventHotKey(ref)
            carbonHotKeyRef = nil
        }
        if let handler = carbonEventHandler {
            RemoveEventHandler(handler)
            carbonEventHandler = nil
        }
    }

    // MARK: - Event Handling

    private func handleCGEvent(type: CGEventType, event: CGEvent) {
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags

        if type == .flagsChanged {
            let debugMsg = "检测到修饰键 keyCode=\(keyCode)"
            DispatchQueue.main.async { [weak self] in
                self?.lastEventDebug = debugMsg
            }
        }

        // Escape cancels an active recording
        if type == .keyDown && keyCode == 53 {
            DispatchQueue.main.async { [weak self] in
                if self?.isCurrentlyRecording?() == true {
                    self?.isKeyPressed = false
                    self?.onCancelRecording?()
                }
            }
            return
        }

        switch hotkey {
        case .rightOption:
            guard type == .flagsChanged && keyCode == 61 else { return }
            let pressed = flags.contains(.maskAlternate)
            handleTriggerTransition(pressed: pressed)

        case .rightCommand:
            guard type == .flagsChanged && keyCode == 54 else { return }
            let pressed = flags.contains(.maskCommand)
            handleTriggerTransition(pressed: pressed)

        case .fnKey:
            guard type == .flagsChanged && keyCode == 63 else { return }
            let pressed = flags.contains(.maskSecondaryFn)
            handleTriggerTransition(pressed: pressed)

        case .optionS, .optionD, .controlShiftSpace:
            // Handled reliably across all apps by Carbon RegisterEventHotKey (zero-permission, no double-trigger)
            return
        }
    }

    private func handleNSEvent(_ event: NSEvent) {
        let keyCode = Int(event.keyCode)
        let flags = event.modifierFlags

        if event.type == .flagsChanged {
            DispatchQueue.main.async { [weak self] in
                self?.lastEventDebug = "检测到修饰键(备用) keyCode=\(keyCode)"
            }
        }

        if event.type == .keyDown && keyCode == 53 {
            if isCurrentlyRecording?() == true {
                isKeyPressed = false
                onCancelRecording?()
            }
            return
        }

        switch hotkey {
        case .rightOption:
            guard event.type == .flagsChanged && keyCode == 61 else { return }
            handleTriggerTransition(pressed: flags.contains(.option))

        case .rightCommand:
            guard event.type == .flagsChanged && keyCode == 54 else { return }
            handleTriggerTransition(pressed: flags.contains(.command))

        case .fnKey:
            guard event.type == .flagsChanged && keyCode == 63 else { return }
            handleTriggerTransition(pressed: flags.contains(.function))

        case .optionS, .optionD, .controlShiftSpace:
            return
        }
    }

    private func handleTriggerTransition(pressed: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            switch self.triggerMode {
            case .holdToTalk:
                // Smart Hybrid Mode (like Typeless):
                // - Hold >= 0.4s and release -> Push-to-talk (stops & transcribes on release)
                // - Quick tap < 0.4s -> Stays recording (hands-free); press again to stop & transcribe!
                if pressed && !self.isKeyPressed {
                    self.isKeyPressed = true
                    self.pressStartTime = Date()
                    if self.isCurrentlyRecording?() == true {
                        // Second press while in hands-free recording stops & transcribes
                        self.pressStartTime = nil
                        self.onStopRecording?()
                    } else {
                        self.onStartRecording?()
                    }
                } else if !pressed && self.isKeyPressed {
                    self.isKeyPressed = false
                    if let start = self.pressStartTime {
                        let held = Date().timeIntervalSince(start)
                        self.pressStartTime = nil
                        if held >= 0.40 && self.isCurrentlyRecording?() == true {
                            self.onStopRecording?()
                        }
                        // If held < 0.40s, keep recording hands-free until the next tap!
                    }
                }

            case .toggle:
                if pressed && !self.isKeyPressed {
                    self.isKeyPressed = true
                    if self.isCurrentlyRecording?() == true {
                        self.onStopRecording?()
                    } else {
                        self.onStartRecording?()
                    }
                } else if !pressed {
                    self.isKeyPressed = false
                }
            }
        }
    }
}

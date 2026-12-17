import Foundation
@preconcurrency import GameController
import Observation
import PrismCore
import Synchronization

#if os(macOS)
import AppKit
import CoreGraphics
#endif

@MainActor
@Observable
public final class UnifiedInputHub: InputEventSource, @unchecked Sendable {
    public private(set) var connectedControllers: [GCController] = []
    public private(set) var connectedControllerNames: [String] = []
    public private(set) var latestState = GamepadInputState()
    public private(set) var isPointerLocked = false
    public private(set) var hapticsEnabled = true
    public var controllerProfile = ControllerProfileConfig()
    public var onOverlayToggleChord: (@MainActor () -> Void)?
    public var onPointerLockChanged: (@MainActor (Bool) -> Void)?

    public nonisolated var connectedGamepadCount: Int {
        stateLock.withLock { $0.controllerCount }
    }

    private struct CallbackStorage: Sendable {
        var controllerCount = 0
        var pointerLocked = false
        var gamepadHandlers: [UUID: @Sendable (GamepadInputState) -> Void] = [:]
        var mouseHandlers: [UUID: @Sendable (MouseInputEvent) -> Void] = [:]
        var keyboardHandlers: [UUID: @Sendable (KeyboardInputEvent) -> Void] = [:]
        var cachedGamepadHandlers: [@Sendable (GamepadInputState) -> Void] = []
        var cachedMouseHandlers: [@Sendable (MouseInputEvent) -> Void] = []
        var cachedKeyboardHandlers: [@Sendable (KeyboardInputEvent) -> Void] = []
    }

    private struct ObserverBox: @unchecked Sendable {
        let token: NSObjectProtocol
    }

    #if os(macOS)
    private struct MonitorBox: @unchecked Sendable {
        let monitor: Any
    }
    #endif

    private nonisolated let stateLock = Mutex(CallbackStorage())
    private nonisolated let observerLock = Mutex<[ObserverBox]>([])
    #if os(macOS)
    private nonisolated let monitorLock = Mutex<MonitorBox?>(nil)
    #endif
    private let hapticsEngine = ControllerHapticsEngine()
    private var pollTimer: Timer?
    private var lastEmittedStates: [Int: GamepadInputState] = [:]
    private var lastEmitTimes: [Int: TimeInterval] = [:]
    private var overlayChordHeld = false

    public init() {
        startObservingDevices()
    }

    deinit {
        let tokens = observerLock.withLock { current -> [ObserverBox] in
            let copy = current
            current.removeAll()
            return copy
        }
        for box in tokens {
            NotificationCenter.default.removeObserver(box.token)
        }
        #if os(macOS)
        if let box = monitorLock.withLock({ current -> MonitorBox? in
            let copy = current
            current = nil
            return copy
        }) {
            DispatchQueue.main.async {
                NSEvent.removeMonitor(box.monitor)
            }
        }
        #endif
    }

    public func setHapticsEnabled(_ enabled: Bool) {
        hapticsEnabled = enabled
        if !enabled {
            hapticsEngine.stopAll()
        }
    }

    public func setPointerLocked(_ locked: Bool) {
        guard locked != isPointerLocked else { return }
        isPointerLocked = locked
        stateLock.withLock { $0.pointerLocked = locked }
        #if os(macOS)
        if locked {
            CGAssociateMouseAndMouseCursorPosition(0)
            NSCursor.hide()
        } else {
            CGAssociateMouseAndMouseCursorPosition(1)
            NSCursor.unhide()
        }
        #endif
        onPointerLockChanged?(locked)
    }

    public func injectVirtualGamepadState(_ state: GamepadInputState) {
        latestState = state
        emitGamepadState(state)
    }

    public func injectMouseEvent(_ event: MouseInputEvent) {
        emitMouseEvent(event)
    }

    public func injectKeyboardEvent(_ event: KeyboardInputEvent) {
        emitKeyboardEvent(event)
    }

    public func pulseButton(_ button: GamepadButtonMask) {
        let base = latestState
        var pressed = base
        pressed.buttons.insert(button)
        emitGamepadState(pressed)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard let self else { return }
            var released = self.latestState
            released.buttons.remove(button)
            self.emitGamepadState(released)
        }
    }

    public func injectQuickKey(
        hidUsageCode: UInt16,
        shift: Bool = false,
        control: Bool = false,
        alt: Bool = false,
        command: Bool = false
    ) {
        emitKeyboardEvent(KeyboardInputEvent(
            hidUsageCode: hidUsageCode,
            isDown: true,
            shift: shift,
            control: control,
            alt: alt,
            command: command
        ))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(45))
            self?.emitKeyboardEvent(KeyboardInputEvent(
                hidUsageCode: hidUsageCode,
                isDown: false,
                shift: shift,
                control: control,
                alt: alt,
                command: command
            ))
        }
    }

    public func injectTextInput(
        _ text: String,
        pressEnterBefore: Bool = false,
        pressEnterAfter: Bool = false
    ) {
        var sequence: [(usage: UInt16, shift: Bool)] = []
        if pressEnterBefore {
            sequence.append((40, false))
        }
        for scalar in text.unicodeScalars {
            guard let mapping = Self.hidMapping(for: scalar) else { continue }
            sequence.append(mapping)
        }
        if pressEnterAfter {
            sequence.append((40, false))
        }
        guard !sequence.isEmpty else { return }
        Task { @MainActor [weak self] in
            for key in sequence {
                guard let self else { return }
                self.emitKeyboardEvent(KeyboardInputEvent(
                    hidUsageCode: key.usage,
                    isDown: true,
                    shift: key.shift
                ))
                try? await Task.sleep(for: .milliseconds(16))
                self.emitKeyboardEvent(KeyboardInputEvent(
                    hidUsageCode: key.usage,
                    isDown: false,
                    shift: key.shift
                ))
                try? await Task.sleep(for: .milliseconds(12))
            }
        }
    }

    private static func hidMapping(for scalar: UnicodeScalar) -> (usage: UInt16, shift: Bool)? {
        let v = scalar.value
        if v >= 97 && v <= 122 {
            return (UInt16(4 + (v - 97)), false)
        }
        if v >= 65 && v <= 90 {
            return (UInt16(4 + (v - 65)), true)
        }
        if v >= 49 && v <= 57 {
            return (UInt16(30 + (v - 49)), false)
        }
        switch scalar {
        case "0": return (39, false)
        case "\n", "\r": return (40, false)
        case "\t": return (43, false)
        case " ": return (44, false)
        case "-": return (45, false)
        case "_": return (45, true)
        case "=": return (46, false)
        case "+": return (46, true)
        case "[": return (47, false)
        case "{": return (47, true)
        case "]": return (48, false)
        case "}": return (48, true)
        case "\\": return (49, false)
        case "|": return (49, true)
        case ";": return (51, false)
        case ":": return (51, true)
        case "'": return (52, false)
        case "\"": return (52, true)
        case "`": return (53, false)
        case "~": return (53, true)
        case ",": return (54, false)
        case "<": return (54, true)
        case ".": return (55, false)
        case ">": return (55, true)
        case "/": return (56, false)
        case "?": return (56, true)
        case "!": return (30, true)
        case "@": return (31, true)
        case "#": return (32, true)
        case "$": return (33, true)
        case "%": return (34, true)
        case "^": return (35, true)
        case "&": return (36, true)
        case "*": return (37, true)
        case "(": return (38, true)
        case ")": return (39, true)
        default: return nil
        }
    }

    public nonisolated func addGamepadHandler(_ handler: @escaping @Sendable (GamepadInputState) -> Void) -> UUID {
        let id = UUID()
        stateLock.withLock {
            $0.gamepadHandlers[id] = handler
            $0.cachedGamepadHandlers = Array($0.gamepadHandlers.values)
        }
        return id
    }

    public nonisolated func removeGamepadHandler(_ id: UUID) {
        stateLock.withLock {
            $0.gamepadHandlers.removeValue(forKey: id)
            $0.cachedGamepadHandlers = Array($0.gamepadHandlers.values)
        }
    }

    public nonisolated func addMouseHandler(_ handler: @escaping @Sendable (MouseInputEvent) -> Void) -> UUID {
        let id = UUID()
        stateLock.withLock {
            $0.mouseHandlers[id] = handler
            $0.cachedMouseHandlers = Array($0.mouseHandlers.values)
        }
        return id
    }

    public nonisolated func removeMouseHandler(_ id: UUID) {
        stateLock.withLock {
            $0.mouseHandlers.removeValue(forKey: id)
            $0.cachedMouseHandlers = Array($0.mouseHandlers.values)
        }
    }

    public nonisolated func addKeyboardHandler(_ handler: @escaping @Sendable (KeyboardInputEvent) -> Void) -> UUID {
        let id = UUID()
        stateLock.withLock {
            $0.keyboardHandlers[id] = handler
            $0.cachedKeyboardHandlers = Array($0.keyboardHandlers.values)
        }
        return id
    }

    public nonisolated func removeKeyboardHandler(_ id: UUID) {
        stateLock.withLock {
            $0.keyboardHandlers.removeValue(forKey: id)
            $0.cachedKeyboardHandlers = Array($0.keyboardHandlers.values)
        }
    }

    public nonisolated func triggerHaptics(_ command: HapticCommand) {
        Task { @MainActor [weak self] in
            guard let self, self.hapticsEnabled else { return }
            self.hapticsEngine.play(command)
        }
    }

    private func startObservingDevices() {
        let center = NotificationCenter.default
        let names: [NSNotification.Name] = [
            .GCControllerDidConnect,
            .GCControllerDidDisconnect,
            .GCMouseDidConnect,
            .GCMouseDidDisconnect,
            .GCKeyboardDidConnect,
            .GCKeyboardDidDisconnect,
        ]
        var added: [ObserverBox] = []
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshDevices()
                }
            }
            added.append(ObserverBox(token: token))
        }
        observerLock.withLock { $0.append(contentsOf: added) }
        #if os(macOS)
        let releaseNames: [NSNotification.Name] = [
            NSApplication.didResignActiveNotification,
            NSWindow.didResignKeyNotification,
        ]
        var releaseTokens: [ObserverBox] = []
        for name in releaseNames {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.setPointerLocked(false)
                }
            }
            releaseTokens.append(ObserverBox(token: token))
        }
        observerLock.withLock { $0.append(contentsOf: releaseTokens) }

        if monitorLock.withLock({ $0 == nil }) {
            let monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let isCtrlOpt = flags.contains(.control) && flags.contains(.option)
                let isOptEsc = event.type == .keyDown && event.keyCode == 53 && flags.contains(.option)
                let isCmdShiftL = event.type == .keyDown
                    && event.keyCode == 37
                    && flags.contains(.command)
                    && flags.contains(.shift)
                if isCtrlOpt || isOptEsc || isCmdShiftL {
                    let released = MainActor.assumeIsolated { () -> Bool in
                        guard let self, self.isPointerLocked else { return false }
                        self.setPointerLocked(false)
                        return true
                    }
                    if released {
                        return nil
                    }
                }
                return event
            }
            if let monitor {
                monitorLock.withLock { $0 = MonitorBox(monitor: monitor) }
            }
        }
        #endif
        #if os(macOS) || os(visionOS) || os(iOS)
        GCController.shouldMonitorBackgroundEvents = true
        #endif
        GCController.startWirelessControllerDiscovery {}
        refreshDevices()
    }

    private func refreshDevices() {
        connectedControllers = GCController.controllers()
        connectedControllerNames = connectedControllers.map { controller in
            controller.vendorName ?? controller.productCategory
        }
        stateLock.withLock { $0.controllerCount = connectedControllers.count }
        for controller in connectedControllers {
            if let motion = controller.motion, motion.sensorsRequireManualActivation && !motion.sensorsActive {
                motion.sensorsActive = true
            }
        }
        if connectedControllers.isEmpty {
            pollTimer?.invalidate()
            pollTimer = nil
            lastEmittedStates.removeAll()
            lastEmitTimes.removeAll()
            if latestState != GamepadInputState() {
                latestState = GamepadInputState()
            }
        } else {
            startPollingIfNeeded()
        }

        if let mouse = GCMouse.current?.mouseInput {
            mouse.mouseMovedHandler = { [weak self] _, dx, dy in
                guard let self else { return }
                #if os(macOS)
                guard self.stateLock.withLock({ $0.pointerLocked }) else { return }
                #endif
                let clampedX = Int16(clamping: Int(dx.rounded()))
                let clampedY = Int16(clamping: Int(-dy.rounded()))
                self.emitMouseEvent(.relativeMove(dx: clampedX, dy: clampedY))
            }
            mouse.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self else { return }
                #if os(macOS)
                guard self.stateLock.withLock({ $0.pointerLocked }) else { return }
                #endif
                self.emitMouseEvent(.button(index: 1, isDown: pressed))
            }
            mouse.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self else { return }
                #if os(macOS)
                guard self.stateLock.withLock({ $0.pointerLocked }) else { return }
                #endif
                self.emitMouseEvent(.button(index: 2, isDown: pressed))
            }
            mouse.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
                guard let self else { return }
                #if os(macOS)
                guard self.stateLock.withLock({ $0.pointerLocked }) else { return }
                #endif
                self.emitMouseEvent(.button(index: 3, isDown: pressed))
            }
            mouse.scroll.yAxis.valueChangedHandler = { [weak self] _, value in
                guard let self else { return }
                #if os(macOS)
                guard self.stateLock.withLock({ $0.pointerLocked }) else { return }
                #endif
                let delta = Int16(clamping: Int((value * 120).rounded()))
                if delta != 0 {
                    self.emitMouseEvent(.wheel(deltaY: delta))
                }
            }
        }

        if let keyboard = GCKeyboard.coalesced?.keyboardInput {
            keyboard.keyChangedHandler = { [weak self] input, _, keyCode, pressed in
                let shift = input.button(forKeyCode: .leftShift)?.isPressed == true
                    || input.button(forKeyCode: .rightShift)?.isPressed == true
                let ctrl = input.button(forKeyCode: .leftControl)?.isPressed == true
                    || input.button(forKeyCode: .rightControl)?.isPressed == true
                let alt = input.button(forKeyCode: .leftAlt)?.isPressed == true
                    || input.button(forKeyCode: .rightAlt)?.isPressed == true
                let cmd = input.button(forKeyCode: .leftGUI)?.isPressed == true
                    || input.button(forKeyCode: .rightGUI)?.isPressed == true

                #if os(macOS)
                if pressed && ((ctrl && alt) || (alt && keyCode == .escape) || (cmd && shift && keyCode == .keyL)) {
                    let locked = self?.stateLock.withLock { $0.pointerLocked } ?? false
                    if locked {
                        Task { @MainActor [weak self] in
                            self?.setPointerLocked(false)
                        }
                        return
                    }
                }
                #endif

                self?.emitKeyboardEvent(KeyboardInputEvent(
                    hidUsageCode: UInt16(clamping: keyCode.rawValue),
                    isDown: pressed,
                    shift: shift,
                    control: ctrl,
                    alt: alt,
                    command: cmd
                ))
            }
        }
    }

    private func startPollingIfNeeded() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollControllers()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func pollControllers() {
        guard !connectedControllers.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for (idx, controller) in connectedControllers.prefix(4).enumerated() {
            let state = snapshot(controller: controller, index: idx)
            if idx == 0 {
                if latestState != state {
                    latestState = state
                }
                let chordPressed = state.buttons.contains([.leftShoulder, .rightShoulder, .start])
                if chordPressed && !overlayChordHeld {
                    overlayChordHeld = true
                    onOverlayToggleChord?()
                } else if !chordPressed {
                    overlayChordHeld = false
                }
            }
            let changed = lastEmittedStates[idx] != state
            let dueKeepalive = (now - (lastEmitTimes[idx] ?? 0)) >= 0.10
            if changed || dueKeepalive {
                lastEmittedStates[idx] = state
                lastEmitTimes[idx] = now
                emitGamepadState(state)
            }
        }
    }

    private func snapshot(controller: GCController, index: Int) -> GamepadInputState {
        guard let pad = controller.extendedGamepad else {
            return GamepadInputState(controllerIndex: index)
        }
        var buttons = GamepadButtonMask()
        if pad.dpad.up.isPressed { buttons.insert(.dpadUp) }
        if pad.dpad.down.isPressed { buttons.insert(.dpadDown) }
        if pad.dpad.left.isPressed { buttons.insert(.dpadLeft) }
        if pad.dpad.right.isPressed { buttons.insert(.dpadRight) }
        if pad.buttonMenu.isPressed { buttons.insert(.start) }
        if pad.buttonOptions?.isPressed == true { buttons.insert(.back) }
        if pad.leftThumbstickButton?.isPressed == true { buttons.insert(.leftThumb) }
        if pad.rightThumbstickButton?.isPressed == true { buttons.insert(.rightThumb) }
        if pad.leftShoulder.isPressed { buttons.insert(.leftShoulder) }
        if pad.rightShoulder.isPressed { buttons.insert(.rightShoulder) }
        if pad.buttonHome?.isPressed == true { buttons.insert(.guide) }

        if controllerProfile.swapNintendoFaceButtons {
            if pad.buttonA.isPressed { buttons.insert(.east) }
            if pad.buttonB.isPressed { buttons.insert(.south) }
            if pad.buttonX.isPressed { buttons.insert(.north) }
            if pad.buttonY.isPressed { buttons.insert(.west) }
        } else {
            if pad.buttonA.isPressed { buttons.insert(.south) }
            if pad.buttonB.isPressed { buttons.insert(.east) }
            if pad.buttonX.isPressed { buttons.insert(.west) }
            if pad.buttonY.isPressed { buttons.insert(.north) }
        }

        var tpX: Float = 0
        var tpY: Float = 0
        var tpActive = false
        if let dualSense = pad as? GCDualSenseGamepad {
            if dualSense.touchpadButton.isPressed { buttons.insert(.touchpad) }
            tpX = dualSense.touchpadPrimary.xAxis.value
            tpY = dualSense.touchpadPrimary.yAxis.value
            tpActive = abs(tpX) > 0.001 || abs(tpY) > 0.001 || dualSense.touchpadButton.isPressed
        } else if let dualShock = pad as? GCDualShockGamepad {
            if dualShock.touchpadButton.isPressed { buttons.insert(.touchpad) }
        }

        let (lx, ly) = Self.applyRadialDeadzone(
            x: pad.leftThumbstick.xAxis.value,
            y: pad.leftThumbstick.yAxis.value,
            deadzone: controllerProfile.leftStickDeadzone
        )
        var (rx, ry) = Self.applyRadialDeadzone(
            x: pad.rightThumbstick.xAxis.value,
            y: pad.rightThumbstick.yAxis.value,
            deadzone: controllerProfile.rightStickDeadzone
        )

        let lt = pad.leftTrigger.value >= controllerProfile.triggerThreshold ? pad.leftTrigger.value : 0
        let rt = pad.rightTrigger.value >= controllerProfile.triggerThreshold ? pad.rightTrigger.value : 0

        var gx: Float = 0, gy: Float = 0, gz: Float = 0
        var ax: Float = 0, ay: Float = 1, az: Float = 0
        var qx: Float = 0, qy: Float = 0, qz: Float = 0, qw: Float = 1
        var hasMotion = false

        if controllerProfile.enableGyroMotion, let motion = controller.motion {
            hasMotion = true
            gx = Float(motion.rotationRate.x)
            gy = Float(motion.rotationRate.y)
            gz = Float(motion.rotationRate.z)
            ax = Float(motion.gravity.x + motion.userAcceleration.x)
            ay = Float(motion.gravity.y + motion.userAcceleration.y)
            az = Float(motion.gravity.z + motion.userAcceleration.z)
            if motion.hasAttitude {
                qx = Float(motion.attitude.x)
                qy = Float(motion.attitude.y)
                qz = Float(motion.attitude.z)
                qw = Float(motion.attitude.w)
            }
            if controllerProfile.enableGyroAimingToRightStick && lt > 0.25 {
                let scale = controllerProfile.gyroSensitivity * 0.22
                rx = max(-1, min(1, rx - gz * scale))
                ry = max(-1, min(1, ry + gx * scale))
            }
        }

        let isSony = pad is GCDualSenseGamepad || pad is GCDualShockGamepad
        return GamepadInputState(
            controllerIndex: index,
            buttons: buttons,
            leftTrigger: lt,
            rightTrigger: rt,
            leftStickX: lx,
            leftStickY: ly,
            rightStickX: rx,
            rightStickY: ry,
            isSonyController: isSony,
            gyroX: gx,
            gyroY: gy,
            gyroZ: gz,
            accelX: ax,
            accelY: ay,
            accelZ: az,
            quatX: qx,
            quatY: qy,
            quatZ: qz,
            quatW: qw,
            hasMotionData: hasMotion,
            touchpadX: tpX,
            touchpadY: tpY,
            touchpadActive: tpActive
        )
    }

    public static func applyRadialDeadzone(x: Float, y: Float, deadzone: Float = 0.12) -> (Float, Float) {
        let magnitude = hypot(x, y)
        guard magnitude > deadzone else { return (0, 0) }
        let clampedMag = min(1.0, magnitude)
        let rescaled = (clampedMag - deadzone) / max(1.0 - deadzone, 0.001)
        let scale = rescaled / magnitude
        return (max(-1, min(1, x * scale)), max(-1, min(1, y * scale)))
    }

    private nonisolated func emitGamepadState(_ state: GamepadInputState) {
        let handlers = stateLock.withLock { $0.cachedGamepadHandlers }
        for handler in handlers { handler(state) }
    }

    private nonisolated func emitMouseEvent(_ event: MouseInputEvent) {
        let handlers = stateLock.withLock { $0.cachedMouseHandlers }
        for handler in handlers { handler(event) }
    }

    private nonisolated func emitKeyboardEvent(_ event: KeyboardInputEvent) {
        let handlers = stateLock.withLock { $0.cachedKeyboardHandlers }
        for handler in handlers { handler(event) }
    }
}

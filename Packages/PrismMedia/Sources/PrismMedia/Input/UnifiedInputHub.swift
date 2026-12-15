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
    public private(set) var latestState = GamepadInputState()
    public private(set) var isPointerLocked = false
    public private(set) var hapticsEnabled = true

    public nonisolated var connectedGamepadCount: Int {
        stateLock.withLock { $0.controllerCount }
    }

    private struct CallbackStorage: Sendable {
        var controllerCount = 0
        var gamepadHandlers: [UUID: @Sendable (GamepadInputState) -> Void] = [:]
        var mouseHandlers: [UUID: @Sendable (MouseInputEvent) -> Void] = [:]
        var keyboardHandlers: [UUID: @Sendable (KeyboardInputEvent) -> Void] = [:]
    }

    private struct ObserverBox: @unchecked Sendable {
        let token: NSObjectProtocol
    }

    private nonisolated let stateLock = Mutex(CallbackStorage())
    private nonisolated let observerLock = Mutex<[ObserverBox]>([])
    private let hapticsEngine = ControllerHapticsEngine()
    private var pollTimer: Timer?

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
    }

    public func setHapticsEnabled(_ enabled: Bool) {
        hapticsEnabled = enabled
        if !enabled {
            hapticsEngine.stopAll()
        }
    }

    public func setPointerLocked(_ locked: Bool) {
        isPointerLocked = locked
        #if os(macOS)
        if locked {
            CGAssociateMouseAndMouseCursorPosition(0)
            NSCursor.hide()
        } else {
            CGAssociateMouseAndMouseCursorPosition(1)
            NSCursor.unhide()
        }
        #endif
    }

    public func injectVirtualGamepadState(_ state: GamepadInputState) {
        latestState = state
        emitGamepadState(state)
    }

    public nonisolated func addGamepadHandler(_ handler: @escaping @Sendable (GamepadInputState) -> Void) -> UUID {
        let id = UUID()
        stateLock.withLock { $0.gamepadHandlers[id] = handler }
        return id
    }

    public nonisolated func removeGamepadHandler(_ id: UUID) {
        _ = stateLock.withLock { $0.gamepadHandlers.removeValue(forKey: id) }
    }

    public nonisolated func addMouseHandler(_ handler: @escaping @Sendable (MouseInputEvent) -> Void) -> UUID {
        let id = UUID()
        stateLock.withLock { $0.mouseHandlers[id] = handler }
        return id
    }

    public nonisolated func removeMouseHandler(_ id: UUID) {
        _ = stateLock.withLock { $0.mouseHandlers.removeValue(forKey: id) }
    }

    public nonisolated func addKeyboardHandler(_ handler: @escaping @Sendable (KeyboardInputEvent) -> Void) -> UUID {
        let id = UUID()
        stateLock.withLock { $0.keyboardHandlers[id] = handler }
        return id
    }

    public nonisolated func removeKeyboardHandler(_ id: UUID) {
        _ = stateLock.withLock { $0.keyboardHandlers.removeValue(forKey: id) }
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
            .GCKeyboardDidConnect,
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
        GCController.startWirelessControllerDiscovery {}
        refreshDevices()
        startPollingIfNeeded()
    }

    private func refreshDevices() {
        connectedControllers = GCController.controllers()
        stateLock.withLock { $0.controllerCount = connectedControllers.count }

        if let mouse = GCMouse.current?.mouseInput {
            mouse.mouseMovedHandler = { [weak self] _, dx, dy in
                guard let self else { return }
                let clampedX = Int16(clamping: Int(dx.rounded()))
                let clampedY = Int16(clamping: Int(-dy.rounded()))
                self.emitMouseEvent(.relativeMove(dx: clampedX, dy: clampedY))
            }
            mouse.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
                self?.emitMouseEvent(.button(index: 1, isDown: pressed))
            }
            mouse.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
                self?.emitMouseEvent(.button(index: 2, isDown: pressed))
            }
            mouse.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
                self?.emitMouseEvent(.button(index: 3, isDown: pressed))
            }
            mouse.scroll.yAxis.valueChangedHandler = { [weak self] _, value in
                let delta = Int16(clamping: Int((value * 120).rounded()))
                if delta != 0 {
                    self?.emitMouseEvent(.wheel(deltaY: delta))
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
            Task { @MainActor [weak self] in
                self?.pollControllers()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func pollControllers() {
        guard !connectedControllers.isEmpty else { return }
        for (idx, controller) in connectedControllers.prefix(4).enumerated() {
            let state = snapshot(controller: controller, index: idx)
            if idx == 0 {
                latestState = state
            }
            emitGamepadState(state)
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
        if pad.buttonA.isPressed { buttons.insert(.south) }
        if pad.buttonB.isPressed { buttons.insert(.east) }
        if pad.buttonX.isPressed { buttons.insert(.west) }
        if pad.buttonY.isPressed { buttons.insert(.north) }

        let isSony = pad is GCDualSenseGamepad || pad is GCDualShockGamepad
        return GamepadInputState(
            controllerIndex: index,
            buttons: buttons,
            leftTrigger: pad.leftTrigger.value,
            rightTrigger: pad.rightTrigger.value,
            leftStickX: applyDeadzone(pad.leftThumbstick.xAxis.value),
            leftStickY: applyDeadzone(pad.leftThumbstick.yAxis.value),
            rightStickX: applyDeadzone(pad.rightThumbstick.xAxis.value),
            rightStickY: applyDeadzone(pad.rightThumbstick.yAxis.value),
            isSonyController: isSony
        )
    }

    private func applyDeadzone(_ value: Float, threshold: Float = 0.08) -> Float {
        abs(value) < threshold ? 0 : max(-1, min(1, value))
    }

    private nonisolated func emitGamepadState(_ state: GamepadInputState) {
        let handlers = stateLock.withLock { Array($0.gamepadHandlers.values) }
        for handler in handlers { handler(state) }
    }

    private nonisolated func emitMouseEvent(_ event: MouseInputEvent) {
        let handlers = stateLock.withLock { Array($0.mouseHandlers.values) }
        for handler in handlers { handler(event) }
    }

    private nonisolated func emitKeyboardEvent(_ event: KeyboardInputEvent) {
        let handlers = stateLock.withLock { Array($0.keyboardHandlers.values) }
        for handler in handlers { handler(event) }
    }
}

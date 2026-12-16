import CoreVideo
import Foundation

public enum PixelColorSpace: String, Codable, Sendable {
    case sdr709
    case hdr10PQ
    case hdrHLG
    case linearP3
}

public struct DecodedPixelFrame: @unchecked Sendable {
    public let pixelBuffer: CVPixelBuffer
    public let timestampNs: Int64
    public let width: Int
    public let height: Int
    public let is10Bit: Bool
    public let isHDR: Bool
    public let colorSpace: PixelColorSpace

    public init(
        pixelBuffer: CVPixelBuffer,
        timestampNs: Int64,
        width: Int,
        height: Int,
        is10Bit: Bool,
        isHDR: Bool,
        colorSpace: PixelColorSpace
    ) {
        self.pixelBuffer = pixelBuffer
        self.timestampNs = timestampNs
        self.width = width
        self.height = height
        self.is10Bit = is10Bit
        self.isHDR = isHDR
        self.colorSpace = colorSpace
    }
}

public protocol VideoFrameSink: AnyObject, Sendable {
    func submitDecodedFrame(_ frame: DecodedPixelFrame)
    func updateStreamMetrics(_ update: @Sendable (inout StreamMetrics) -> Void)
    func resetVideoSurface()
}

public struct GamepadButtonMask: OptionSet, Hashable, Sendable {
    public let rawValue: UInt16

    public init(rawValue: UInt16) {
        self.rawValue = rawValue
    }

    public static let dpadUp = GamepadButtonMask(rawValue: 0x0001)
    public static let dpadDown = GamepadButtonMask(rawValue: 0x0002)
    public static let dpadLeft = GamepadButtonMask(rawValue: 0x0004)
    public static let dpadRight = GamepadButtonMask(rawValue: 0x0008)
    public static let start = GamepadButtonMask(rawValue: 0x0010)
    public static let back = GamepadButtonMask(rawValue: 0x0020)
    public static let leftThumb = GamepadButtonMask(rawValue: 0x0040)
    public static let rightThumb = GamepadButtonMask(rawValue: 0x0080)
    public static let leftShoulder = GamepadButtonMask(rawValue: 0x0100)
    public static let rightShoulder = GamepadButtonMask(rawValue: 0x0200)
    public static let guide = GamepadButtonMask(rawValue: 0x0400)
    public static let touchpad = GamepadButtonMask(rawValue: 0x0800)
    public static let south = GamepadButtonMask(rawValue: 0x1000)
    public static let east = GamepadButtonMask(rawValue: 0x2000)
    public static let west = GamepadButtonMask(rawValue: 0x4000)
    public static let north = GamepadButtonMask(rawValue: 0x8000)
}

public struct GamepadInputState: Equatable, Sendable {
    public var controllerIndex: Int
    public var buttons: GamepadButtonMask
    public var leftTrigger: Float
    public var rightTrigger: Float
    public var leftStickX: Float
    public var leftStickY: Float
    public var rightStickX: Float
    public var rightStickY: Float
    public var isSonyController: Bool
    public var gyroX: Float
    public var gyroY: Float
    public var gyroZ: Float
    public var accelX: Float
    public var accelY: Float
    public var accelZ: Float
    public var quatX: Float
    public var quatY: Float
    public var quatZ: Float
    public var quatW: Float
    public var hasMotionData: Bool
    public var touchpadX: Float
    public var touchpadY: Float
    public var touchpadActive: Bool

    public init(
        controllerIndex: Int = 0,
        buttons: GamepadButtonMask = [],
        leftTrigger: Float = 0,
        rightTrigger: Float = 0,
        leftStickX: Float = 0,
        leftStickY: Float = 0,
        rightStickX: Float = 0,
        rightStickY: Float = 0,
        isSonyController: Bool = false,
        gyroX: Float = 0,
        gyroY: Float = 0,
        gyroZ: Float = 0,
        accelX: Float = 0,
        accelY: Float = 1,
        accelZ: Float = 0,
        quatX: Float = 0,
        quatY: Float = 0,
        quatZ: Float = 0,
        quatW: Float = 1,
        hasMotionData: Bool = false,
        touchpadX: Float = 0,
        touchpadY: Float = 0,
        touchpadActive: Bool = false
    ) {
        self.controllerIndex = controllerIndex
        self.buttons = buttons
        self.leftTrigger = leftTrigger
        self.rightTrigger = rightTrigger
        self.leftStickX = leftStickX
        self.leftStickY = leftStickY
        self.rightStickX = rightStickX
        self.rightStickY = rightStickY
        self.isSonyController = isSonyController
        self.gyroX = gyroX
        self.gyroY = gyroY
        self.gyroZ = gyroZ
        self.accelX = accelX
        self.accelY = accelY
        self.accelZ = accelZ
        self.quatX = quatX
        self.quatY = quatY
        self.quatZ = quatZ
        self.quatW = quatW
        self.hasMotionData = hasMotionData
        self.touchpadX = touchpadX
        self.touchpadY = touchpadY
        self.touchpadActive = touchpadActive
    }
}

public enum MouseInputEvent: Equatable, Sendable {
    case relativeMove(dx: Int16, dy: Int16)
    case button(index: UInt8, isDown: Bool)
    case wheel(deltaY: Int16)
}

public struct KeyboardInputEvent: Equatable, Sendable {
    public let hidUsageCode: UInt16
    public let isDown: Bool
    public let shift: Bool
    public let control: Bool
    public let alt: Bool
    public let command: Bool

    public init(
        hidUsageCode: UInt16,
        isDown: Bool,
        shift: Bool = false,
        control: Bool = false,
        alt: Bool = false,
        command: Bool = false
    ) {
        self.hidUsageCode = hidUsageCode
        self.isDown = isDown
        self.shift = shift
        self.control = control
        self.alt = alt
        self.command = command
    }
}

public struct HapticCommand: Equatable, Sendable {
    public let controllerIndex: Int
    public let leftMotor: Float
    public let rightMotor: Float
    public let leftTrigger: Float
    public let rightTrigger: Float
    public let durationSeconds: TimeInterval

    public init(
        controllerIndex: Int = 0,
        leftMotor: Float,
        rightMotor: Float,
        leftTrigger: Float = 0,
        rightTrigger: Float = 0,
        durationSeconds: TimeInterval = 0.25
    ) {
        self.controllerIndex = controllerIndex
        self.leftMotor = min(max(leftMotor, 0), 1)
        self.rightMotor = min(max(rightMotor, 0), 1)
        self.leftTrigger = min(max(leftTrigger, 0), 1)
        self.rightTrigger = min(max(rightTrigger, 0), 1)
        self.durationSeconds = durationSeconds
    }
}

public protocol InputEventSource: AnyObject, Sendable {
    var connectedGamepadCount: Int { get }
    func addGamepadHandler(_ handler: @escaping @Sendable (GamepadInputState) -> Void) -> UUID
    func removeGamepadHandler(_ id: UUID)
    func addMouseHandler(_ handler: @escaping @Sendable (MouseInputEvent) -> Void) -> UUID
    func removeMouseHandler(_ id: UUID)
    func addKeyboardHandler(_ handler: @escaping @Sendable (KeyboardInputEvent) -> Void) -> UUID
    func removeKeyboardHandler(_ id: UUID)
    func triggerHaptics(_ command: HapticCommand)
}

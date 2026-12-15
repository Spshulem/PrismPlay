import Foundation

public struct StreamMetrics: Equatable, Sendable {
    public var fps: Double
    public var targetFPS: Int
    public var width: Int
    public var height: Int
    public var bitrateMbps: Double
    public var rttMs: Double
    public var decodeTimeMs: Double
    public var packetLossPercent: Double
    public var codecName: String
    public var is10Bit: Bool
    public var isHDR: Bool
    public var isMetalFXActive: Bool
    public var serverZone: String

    public init(
        fps: Double = 0,
        targetFPS: Int = 60,
        width: Int = 0,
        height: Int = 0,
        bitrateMbps: Double = 0,
        rttMs: Double = 0,
        decodeTimeMs: Double = 0,
        packetLossPercent: Double = 0,
        codecName: String = "—",
        is10Bit: Bool = false,
        isHDR: Bool = false,
        isMetalFXActive: Bool = false,
        serverZone: String = ""
    ) {
        self.fps = fps
        self.targetFPS = targetFPS
        self.width = width
        self.height = height
        self.bitrateMbps = bitrateMbps
        self.rttMs = rttMs
        self.decodeTimeMs = decodeTimeMs
        self.packetLossPercent = packetLossPercent
        self.codecName = codecName
        self.is10Bit = is10Bit
        self.isHDR = isHDR
        self.isMetalFXActive = isMetalFXActive
        self.serverZone = serverZone
    }
}

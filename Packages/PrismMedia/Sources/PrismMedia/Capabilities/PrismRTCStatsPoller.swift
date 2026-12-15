import Foundation
@preconcurrency import LiveKitWebRTC
import PrismCore
import Synchronization

/// Reusable WebRTC `LKRTCStatisticsReport` poller shared by GFN, Xbox, Boosteroid, and Luna providers.
public final nonisolated class PrismRTCStatsPoller: @unchecked Sendable {
    private var task: Task<Void, Never>?
    private let stateLock = Mutex<(prevBytes: UInt64, prevTimeUs: Double)>((0, 0))

    public init() {}

    deinit {
        stop()
    }

    public func start(
        peerConnection: LKRTCPeerConnection,
        sink: any VideoFrameSink,
        onMetrics: (@MainActor @Sendable (StreamMetrics) -> Void)? = nil
    ) {
        stop()
        let weakPC = WeakBox(peerConnection)
        let weakSink = WeakSinkBox(sink)
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled,
                      let pc = weakPC.value,
                      let targetSink = weakSink.value
                else { return }

                let report: LKRTCStatisticsReport = await withCheckedContinuation { cont in
                    pc.statistics { report in
                        cont.resume(returning: report)
                    }
                }
                guard !Task.isCancelled else { return }

                var rttMs: Double = 0
                var bitrateMbps: Double = 0
                var lossPct: Double = 0
                var codecName: String?

                var inboundBytes: UInt64 = 0
                var inboundTimestampUs: Double = 0
                var packetsReceived: Double = 0
                var packetsLost: Double = 0
                var codecID: String?

                for stat in report.statistics.values {
                    if stat.type == "candidate-pair",
                       let state = stat.values["state"] as? String,
                       state == "succeeded",
                       let nominated = stat.values["nominated"] as? NSNumber,
                       nominated.boolValue,
                       let rttSec = stat.values["currentRoundTripTime"] as? NSNumber
                    {
                        rttMs = rttSec.doubleValue * 1000.0
                    } else if stat.type == "inbound-rtp",
                              let kind = (stat.values["kind"] as? String) ?? (stat.values["mediaType"] as? String),
                              kind == "video"
                    {
                        inboundBytes = (stat.values["bytesReceived"] as? NSNumber)?.uint64Value ?? 0
                        inboundTimestampUs = stat.timestamp_us
                        packetsReceived = (stat.values["packetsReceived"] as? NSNumber)?.doubleValue ?? 0
                        packetsLost = (stat.values["packetsLost"] as? NSNumber)?.doubleValue ?? 0
                        codecID = stat.values["codecId"] as? String
                    }
                }

                if let codecID,
                   let codecStat = report.statistics[codecID],
                   let mime = codecStat.values["mimeType"] as? String
                {
                    codecName = mime.replacingOccurrences(of: "video/", with: "")
                }

                if inboundBytes > 0, inboundTimestampUs > 0 {
                    bitrateMbps = self.stateLock.withLock { prev in
                        defer {
                            prev = (inboundBytes, inboundTimestampUs)
                        }
                        guard prev.prevBytes > 0,
                              inboundBytes >= prev.prevBytes,
                              inboundTimestampUs > prev.prevTimeUs
                        else { return 0 }
                        let deltaBits = Double(inboundBytes - prev.prevBytes) * 8.0
                        let deltaSec = (inboundTimestampUs - prev.prevTimeUs) / 1_000_000.0
                        return (deltaBits / deltaSec) / 1_000_000.0
                    }
                }

                let totalPackets = packetsReceived + max(0, packetsLost)
                if totalPackets > 0 {
                    lossPct = (max(0, packetsLost) / totalPackets) * 100.0
                }

                let finalRtt = rttMs
                let finalBitrate = bitrateMbps
                let finalLoss = lossPct
                let finalHasPackets = totalPackets > 0
                let finalCodec = codecName

                targetSink.updateStreamMetrics { metrics in
                    if finalRtt > 0 { metrics.rttMs = finalRtt }
                    if finalBitrate > 0 { metrics.bitrateMbps = finalBitrate }
                    if finalHasPackets { metrics.packetLossPercent = finalLoss }
                    if let finalCodec, !finalCodec.isEmpty { metrics.codecName = finalCodec }
                }
                if let onMetrics {
                    var snapshot = StreamMetrics()
                    snapshot.rttMs = finalRtt
                    snapshot.bitrateMbps = finalBitrate
                    snapshot.packetLossPercent = finalLoss
                    if let finalCodec { snapshot.codecName = finalCodec }
                    await onMetrics(snapshot)
                }
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
        stateLock.withLock { $0 = (0, 0) }
    }
}

private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

private final class WeakSinkBox: @unchecked Sendable {
    weak var value: (any VideoFrameSink)?
    init(_ value: any VideoFrameSink) { self.value = value }
}

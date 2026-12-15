@preconcurrency import CoreHaptics
import Foundation
@preconcurrency import GameController
import os.log
import PrismCore
#if os(iOS)
import UIKit
#endif

private nonisolated let hapticsLog = Logger(subsystem: "org.prismplay", category: "Haptics")

@MainActor
public final class ControllerHapticsEngine {
    private var controllerEngines: [ObjectIdentifier: [GCHapticsLocality: CHHapticEngine]] = [:]

    public init() {}

    public func play(_ command: HapticCommand) {
        let controllers = GCController.controllers()
        if command.controllerIndex < controllers.count {
            let controller = controllers[command.controllerIndex]
            if let haptics = controller.haptics {
                playOnController(controller, haptics: haptics, command: command)
                return
            }
        }
        #if os(iOS)
        let intensity = max(command.leftMotor, command.rightMotor)
        if intensity > 0.05 {
            let generator = UIImpactFeedbackGenerator(style: intensity > 0.6 ? .heavy : .medium)
            generator.prepare()
            generator.impactOccurred(intensity: CGFloat(intensity))
        }
        #endif
    }

    public func stopAll() {
        for map in controllerEngines.values {
            for engine in map.values {
                engine.stop()
            }
        }
        controllerEngines.removeAll()
    }

    private func playOnController(
        _ controller: GCController,
        haptics: GCDeviceHaptics,
        command: HapticCommand
    ) {
        let localities: [(GCHapticsLocality, Float)] = [
            (.leftHandle, command.leftMotor),
            (.rightHandle, command.rightMotor),
            (.leftTrigger, command.leftTrigger),
            (.rightTrigger, command.rightTrigger),
        ]

        let controllerID = ObjectIdentifier(controller)
        var map = controllerEngines[controllerID] ?? [:]

        for (locality, intensity) in localities where haptics.supportedLocalities.contains(locality) {
            guard intensity > 0.01 else { continue }
            let engine: CHHapticEngine
            if let existing = map[locality] {
                engine = existing
            } else if let created = haptics.createEngine(withLocality: locality) {
                try? created.start()
                map[locality] = created
                engine = created
            } else {
                continue
            }

            let event = CHHapticEvent(
                eventType: .hapticContinuous,
                parameters: [
                    CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
                    CHHapticEventParameter(parameterID: .hapticSharpness, value: locality == .rightHandle ? 0.8 : 0.35),
                ],
                relativeTime: 0,
                duration: max(0.04, command.durationSeconds)
            )
            do {
                let pattern = try CHHapticPattern(events: [event], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
            } catch {
                hapticsLog.debug("Haptic playback skipped: \(error.localizedDescription)")
            }
        }

        controllerEngines[controllerID] = map
    }
}

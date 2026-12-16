import Foundation
import PrismCore
import QuartzCore
import SwiftUI

private final class DisplayLinkHolder: @unchecked Sendable {
    var link: CADisplayLink?
    weak var renderer: PrismMetalRenderer?
    weak var metalLayer: CAMetalLayer?

    func invalidate() {
        link?.invalidate()
        link = nil
        if let metalLayer {
            renderer?.detach(metalLayer: metalLayer)
        }
        renderer = nil
        metalLayer = nil
    }
}

#if os(macOS)
import AppKit

public struct PrismVideoSurface: NSViewRepresentable {
    public let renderer: PrismMetalRenderer
    public let targetFPS: Int

    public init(renderer: PrismMetalRenderer, targetFPS: Int = 120) {
        self.renderer = renderer
        self.targetFPS = targetFPS
    }

    public func makeNSView(context: Context) -> PrismMacMetalView {
        let view = PrismMacMetalView(renderer: renderer, targetFPS: targetFPS)
        return view
    }

    public func updateNSView(_ nsView: PrismMacMetalView, context: Context) {
        nsView.updateTargetFPS(targetFPS)
    }
}

public final class PrismMacMetalView: NSView {
    private let renderer: PrismMetalRenderer
    private let metalLayer = CAMetalLayer()
    private nonisolated let linkHolder = DisplayLinkHolder()
    private var targetFPS: Int

    public init(renderer: PrismMetalRenderer, targetFPS: Int) {
        self.renderer = renderer
        self.targetFPS = targetFPS
        super.init(frame: .zero)
        wantsLayer = true
        layer = metalLayer
        linkHolder.renderer = renderer
        linkHolder.metalLayer = metalLayer
        renderer.attach(metalLayer: metalLayer)
        setupDisplayLink()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        linkHolder.invalidate()
    }

    public override func makeBackingLayer() -> CALayer {
        metalLayer
    }

    public override func layout() {
        super.layout()
        let scale = window?.backingScaleFactor ?? 2.0
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(
            width: max(bounds.width * scale, 2),
            height: max(bounds.height * scale, 2)
        )
    }

    public func updateTargetFPS(_ fps: Int) {
        guard targetFPS != fps else { return }
        targetFPS = fps
        let clamped = Float(min(max(fps, 30), 120))
        linkHolder.link?.preferredFrameRateRange = CAFrameRateRange(
            minimum: min(60, clamped),
            maximum: clamped,
            preferred: clamped
        )
    }

    private func setupDisplayLink() {
        let link = self.displayLink(target: self, selector: #selector(handleDisplayLink))
        let clamped = Float(min(max(targetFPS, 30), 120))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: min(60, clamped),
            maximum: clamped,
            preferred: clamped
        )
        link.add(to: .main, forMode: .common)
        linkHolder.link = link
    }

    @objc private func handleDisplayLink() {
        let headroom = Double(window?.screen?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1.0)
        renderer.renderNextFrame(edrHeadroom: headroom)
    }
}

#else
import UIKit
#if os(visionOS)
import GameController
#endif

public struct PrismVideoSurface: UIViewRepresentable {
    public let renderer: PrismMetalRenderer
    public let targetFPS: Int

    public init(renderer: PrismMetalRenderer, targetFPS: Int = 120) {
        self.renderer = renderer
        self.targetFPS = targetFPS
    }

    public func makeUIView(context: Context) -> PrismUIKitMetalView {
        PrismUIKitMetalView(renderer: renderer, targetFPS: targetFPS)
    }

    public func updateUIView(_ uiView: PrismUIKitMetalView, context: Context) {
        uiView.updateTargetFPS(targetFPS)
    }
}

public final class PrismUIKitMetalView: UIView {
    public override class var layerClass: AnyClass {
        CAMetalLayer.self
    }

    private let renderer: PrismMetalRenderer
    private nonisolated let linkHolder = DisplayLinkHolder()
    private var targetFPS: Int

    public init(renderer: PrismMetalRenderer, targetFPS: Int) {
        self.renderer = renderer
        self.targetFPS = targetFPS
        super.init(frame: .zero)
        #if os(visionOS)
        isOpaque = false
        backgroundColor = .clear
        #endif
        if let metalLayer = layer as? CAMetalLayer {
            #if os(visionOS)
            metalLayer.isOpaque = false
            metalLayer.backgroundColor = nil
            #endif
            linkHolder.renderer = renderer
            linkHolder.metalLayer = metalLayer
            renderer.attach(metalLayer: metalLayer)
        }
        #if os(visionOS)
        let gcInteraction = GCEventInteraction()
        gcInteraction.handledEventTypes = .gamepad
        if #available(visionOS 26.0, *) {
            gcInteraction.receivesEventsInView = false
        }
        addInteraction(gcInteraction)
        #endif
        setupDisplayLink()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        linkHolder.invalidate()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard let metalLayer = layer as? CAMetalLayer else { return }
        let scale: CGFloat
        #if os(iOS) || os(tvOS)
        scale = window?.screen.scale ?? UIScreen.main.scale
        #else
        scale = 2.0
        #endif
        metalLayer.contentsScale = scale
        metalLayer.drawableSize = CGSize(
            width: max(bounds.width * scale, 2),
            height: max(bounds.height * scale, 2)
        )
    }

    public func updateTargetFPS(_ fps: Int) {
        guard targetFPS != fps else { return }
        targetFPS = fps
        let clamped = Float(min(max(fps, 30), 120))
        linkHolder.link?.preferredFrameRateRange = CAFrameRateRange(
            minimum: min(60, clamped),
            maximum: clamped,
            preferred: clamped
        )
    }

    private func setupDisplayLink() {
        let link = CADisplayLink(target: self, selector: #selector(handleDisplayLink))
        let clamped = Float(min(max(targetFPS, 30), 120))
        link.preferredFrameRateRange = CAFrameRateRange(
            minimum: min(60, clamped),
            maximum: clamped,
            preferred: clamped
        )
        link.add(to: .main, forMode: .common)
        linkHolder.link = link
    }

    @objc private func handleDisplayLink() {
        let headroom: Double
        #if os(iOS)
        headroom = Double(window?.screen.currentEDRHeadroom ?? UIScreen.main.potentialEDRHeadroom)
        #else
        headroom = 2.0
        #endif
        renderer.renderNextFrame(edrHeadroom: headroom)
    }
}
#endif

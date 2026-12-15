# PrismPlay

**PrismPlay** is a free, open-source, 100% MIT/Apache-2.0 unified cloud and remote gaming client built natively in **Swift 6, SwiftUI, Metal, VideoToolbox, and GameController** for **macOS, iOS/iPadOS, and visionOS**.

> **Independent, unofficial open-source project.** PrismPlay is not affiliated with, endorsed by, or sponsored by NVIDIA, Microsoft, Sony, Amazon, or Boosteroid. All streaming sessions require your own legitimate accounts and subscriptions with each provider.

## Features (Milestone 1)

- **Native 5K / 120Hz / 10-bit HDR Engine (`PrismMedia`)**
  - Hardware `VideoToolbox` HEVC **Main10 (`profile-id=2`)** and **AV1** decoding (preserving 10-bit BT.2020 PQ/HLG colorimetry instead of clamping to 8-bit SDR).
  - `CAMetalLayer` Extended Dynamic Range (`rgba16Float`, `wantsExtendedDynamicRangeContent = true`) + zero-copy `CVMetalTextureCache` + optional **MetalFX** spatial upscaling.
  - Up to **120Hz** display pacing (`CADisplayLink` / ProMotion `CAFrameRateRange` / `CVDisplayLink`).
  - Built-in **5K / 120Hz / 10-bit HDR & Controller Self-Test** inside **Video Lab** so you can benchmark the Metal/EDR pipeline and controller haptics locally without an active cloud session.
- **Unified Input & Haptics (`UnifiedInputHub` + `ControllerHapticsEngine`)**
  - `GameController.framework` support for DualSense, Xbox, and MFi controllers.
  - `CoreHaptics` rumble & trigger haptics (with iPhone Taptic Engine fallback).
  - `GCMouse` relative pointer lock + `GCKeyboard` capture (macOS & iPadOS/iOS).
  - Customizable on-screen touch controller overlay on iOS/iPadOS.
- **Pluggable Streaming Providers**
  - **PC Cloud Stream (`ProviderGFN`)** — Full OAuth PKCE & QR/Device Code sign-in, CloudMatch session allocation up to 5K/120Hz/HDR10, WebSocket signaling, custom SDP Main10/AV1/Multiopus negotiation, binary input & haptics.
  - **Console Cloud & Remote Stream (`ProviderXbox`)** — Microsoft Device Code sign-in, XBL/XSTS/GSSV token pipeline, Cloud catalog & home console discovery, WebRTC transport, binary gamepad & vibration feedback.
  - **Clean-Room Roadmap Stubs (`ProviderStubs`)** — Neutral MIT stubs for Remote Console Play & Cloud (PlayStation-compatible), Boosteroid (Apache-2.0 roadmap), Luna, and Local PC Stream (clean-room MIT RTSP/ENet/RTP).

## Building Locally

### Requirements
- Xcode 16+ / Xcode 27.2+ with macOS, iOS, and visionOS SDKs
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Generate & Open
```bash
cd PrismPlay
xcodegen generate
open PrismPlay.xcodeproj
```

Select `PrismPlayMac`, `PrismPlayiOS`, or `PrismPlayVision` and run.

### CLI Build & Test
```bash
xcodebuild -project PrismPlay.xcodeproj -scheme PrismPlayMac -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project PrismPlay.xcodeproj -scheme PrismPlayiOS -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project PrismPlay.xcodeproj -scheme PrismPlayVision -destination 'generic/platform=visionOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

## License

MIT License — see [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

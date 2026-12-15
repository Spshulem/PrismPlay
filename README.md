# PrismPlay

**PrismPlay** is a free, open-source, 100% MIT/Apache-2.0 unified cloud and remote gaming client built natively in **Swift 6, SwiftUI (HIG + Liquid Glass), Metal, VideoToolbox, and GameController** for **macOS, iOS/iPadOS, and visionOS**.

> **Independent, unofficial open-source project.** PrismPlay is not affiliated with, endorsed by, or sponsored by NVIDIA, Microsoft, Sony, Amazon, or Boosteroid. All streaming sessions require your own legitimate accounts, consoles, or subscriptions.

## Architecture & Implemented Milestones

- **Native 5K / 120Hz / 10-bit HDR Engine (`PrismMedia`)**
  - Hardware `VideoToolbox` HEVC **Main10 (`profile-id=2`)**, **AV1**, and **H.264** decoding via both WebRTC (`PrismVideoDecoderFactory`) and direct RTSP/UDP (`PrismDirectVideoDecoder`).
  - `CAMetalLayer` Extended Dynamic Range (`rgba16Float`, `wantsExtendedDynamicRangeContent = true`) + zero-copy `CVMetalTextureCache` + **MetalFX** spatial upscaling.
  - Up to **120Hz** ProMotion display pacing (`CADisplayLink` / `CAFrameRateRange`) and built-in **5K / 120Hz / 10-bit HDR & Controller Self-Test** inside **Video Lab**.
- **Unified Input & Haptics (`UnifiedInputHub` + `ControllerHapticsEngine`)**
  - `GameController.framework` (DualSense, Xbox, MFi) + `CoreHaptics` rumble/trigger haptics + iPhone Taptic Engine fallback + `GCMouse` relative pointer lock + `GCKeyboard` capture + touch overlay.
- **All 8 Ready Clean-Room Streaming Providers (MIT / Apache-2.0)**
  - **PC Cloud Stream (`ProviderGFN`)** — OAuth PKCE & Device Code, CloudMatch up to 5K/120Hz/HDR10, WebRTC Main10/AV1/Multiopus AND **Direct NVST** (`NVSTRtspClient` + `0x4753` RTP depacketizer).
  - **Console Cloud & Remote (`ProviderXbox`)** — Microsoft Device Code, XBL/XSTS/GSSV, Cloud catalog & home console remote play over WebRTC.
  - **Cloud PC (`ProviderBoosteroid`)** — Apache-2.0/MIT `OpenStroid` QR login, catalog/gateways, session enqueue/start, and WebRTC + `ClientDataChannel`.
  - **Home PC (`ProviderMoonlight`)** — Clean-room MIT `_nvstream._tcp` Bonjour discovery, CommonCrypto AES-128-ECB + SHA-256 PIN pairing, `/applist`, RTSP/UDP RTP video into `PrismDirectVideoDecoder`.
  - **Remote Console & Cloud (`ProviderPlayStation`)** — Clean-room MIT PSN PKCE OAuth, UDP `SRCH`/`WAKEUP` console discovery, 8-digit PIN registration, `/sce/rp/session` + DualSense HID & adaptive rumble, and PS Plus Cloud client.
  - **Cloud Library (`ProviderLuna`)** — Clean-room MIT LWA PKCE & Device Code auth, catalog/session allocation, and `LiveKitWebRTC` + `LunaInputCodec`.
- **Native Apple HIG & Liquid Glass UI (`App`)**
  - Adaptive navigation (`NavigationSplitView` on macOS/iPadOS/visionOS, `.tabViewStyle(.sidebarAdaptable)` + `.tabBarMinimizeBehavior(.onScrollDown)` on iOS), native `.searchable` catalogs, `.ornament` floating controls on visionOS, and `#available(iOS 26.0, macOS 26.0, visionOS 26.0, *)` Liquid Glass surfaces with material fallbacks on iOS 18 / macOS 15 / visionOS 2.2.

## Building Locally

```bash
cd PrismPlay
xcodegen generate
open PrismPlay.xcodeproj
```

Select `PrismPlayMac`, `PrismPlayiOS`, or `PrismPlayVision` and build.

## License

MIT License — see [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

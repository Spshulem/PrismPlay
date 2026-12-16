# PrismPlay

**PrismPlay** is a free, open-source, 100% MIT/Apache-2.0 unified cloud and remote game streaming client built natively in **Swift 6, SwiftUI (HIG + Liquid Glass), Metal, VideoToolbox, StoreKit 2, and GameController** for **iOS, iPadOS, macOS, and visionOS**.

> **Independent, unofficial open-source project.** PrismPlay is built by Spencer Shulem · Context Limit and is not affiliated with, endorsed by, or sponsored by NVIDIA, Microsoft, Sony Interactive Entertainment, Amazon, or Boosteroid. All streaming sessions use your own legitimate accounts, subscriptions, or consoles.

---

## Highlights

- **Native 5K / 120Hz / 10-bit HDR Engine (`PrismMedia`)**
  - **Auto Display Match** automatically adapts resolution, refresh rate (up to **120Hz ProMotion** via `CADisplayLink` / `CAFrameRateRange`), and HDR10 dynamically as windows resize or external displays connect.
  - Hardware `VideoToolbox` **HEVC Main10 (`profile-id=2`)**, **AV1**, and **H.264** decoding over both WebRTC (`PrismVideoDecoderFactory`) and direct RTSP/UDP (`PrismDirectVideoDecoder`).
  - `CAMetalLayer` Extended Dynamic Range (`rgba16Float`, `wantsExtendedDynamicRangeContent = true`) + zero-copy `CVMetalTextureCache` + **MetalFX** spatial upscaling.
  - Native Apple `AudioToolbox` Opus audio engine (`PrismOpusAudioPlayer`) alongside WebRTC audio.
- **Unified Input & Haptics (`UnifiedInputHub` + `ControllerHapticsEngine`)**
  - Full `GameController.framework` support (DualSense, Xbox, MFi), `CoreHaptics` controller rumble & adaptive triggers, iPhone Taptic Engine fallback, `GCMouse` relative pointer lock, `GCKeyboard` capture, and touch gamepad overlay.
- **Multi-Service Hub + Web Portal + Built-In Self-Test**
  - **PC Cloud Stream (`ProviderGFN`):** OAuth PKCE & Device Code, CloudMatch up to 5K/120Hz/HDR10, WebRTC Main10/AV1/Multiopus, direct NVST transport, plus persistent fullscreen Web Portal mode.
  - **Console Cloud & Remote (`ProviderXbox`):** Microsoft Device Code, XBL/XSTS/GSSV, Xbox Cloud Gaming WebRTC & home console remote play.
  - **Cloud PC (`ProviderBoosteroid`):** Clean-room MIT/Apache-2.0 session & WebRTC + `ClientDataChannel` transport.
  - **Cloud Library (`ProviderLuna`):** Clean-room fullscreen Web Portal with persistent cookies and controller support.
  - **Remote Console (`ProviderPlayStation`):** Clean-room MIT PS5/PS4 Remote Play stack (`rpcrypt`, secp256k1 ECDH, Takion proto2, Cauchy GF(256) FEC, DualSense HID & rumble).
  - **Home Hub & 5K / HDR Video Lab:** Favorites, Recently Played shortcuts, and offline 5K/120Hz HDR & Controller Self-Test.
- **Zero Subscriptions, Zero Ads, Zero Tracking**
  - 100% free and open source forever — includes an optional App Store **Tip the Developer** jar powered by StoreKit 2.
  - Privacy Policy: [`PRIVACY.md`](PRIVACY.md) · Support: [`SUPPORT.md`](SUPPORT.md)

---

## Building Locally

Requires Xcode 16+ (or Xcode 26+ for Liquid Glass SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
git clone https://github.com/Spshulem/PrismPlay.git
cd PrismPlay
xcodegen generate
open PrismPlay.xcodeproj
```

Choose `PrismPlayiOS`, `PrismPlayMac`, or `PrismPlayVision` (update `DEVELOPMENT_TEAM` in `project.yml` to your own Apple Developer team for physical devices).

Run Swift package unit tests across all core modules:

```bash
for pkg in Packages/*; do swift test --package-path "$pkg"; done
```

---

## License

Released under the **MIT License** — see [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for all MIT / Apache-2.0 / BSD-3 attributions (zero GPL/AGPL dependencies).

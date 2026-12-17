# PrismPlay

**PrismPlay** is a free, open-source, 100% MIT/Apache-2.0 unified cloud and remote game streaming client across **Apple (iOS, iPadOS, macOS, tvOS, visionOS)**, **Linux / Steam Deck**, **Windows**, and **Android**.

> **Independent, unofficial open-source project.** PrismPlay is built by Spencer Shulem · Context Limit and is not affiliated with, endorsed by, or sponsored by NVIDIA, Microsoft, Sony Interactive Entertainment, Amazon, or Boosteroid. All streaming sessions use your own legitimate accounts, subscriptions, or consoles.

---

## Download & Install

| Platform | Package / Channel | Notes |
| --- | --- | --- |
| **Apple (iOS / iPadOS / macOS / visionOS / tvOS)** | [**Join Public TestFlight**](https://testflight.apple.com/join/fpPuEuD6) | Native MetalFX 5K / 120Hz / HDR10 Build + Voice Dictation |
| **macOS (Direct Download)** | [GitHub Releases](https://github.com/Spshulem/PrismPlay/releases/latest) · `brew install --cask spshulem/prismplay/prismplay` | Ad-hoc signed `.dmg` & [`Casks/prismplay.rb`](Casks/prismplay.rb) |
| **Showcase & Docs** | [spshulem.github.io/PrismPlay](https://spshulem.github.io/PrismPlay/) | Platform matrix, architecture & quick-start guide |
| **Steam Deck (SteamOS Gaming Mode)** | `curl -fsSL https://raw.githubusercontent.com/Spshulem/PrismPlay/main/scripts/install-steamdeck.sh \| bash` | Installs `.AppImage`, desktop entry, VA-API & controller flags |
| **Linux (x86_64)** | [GitHub Releases](https://github.com/Spshulem/PrismPlay/releases/latest) | `.AppImage`, `.deb`, `.tar.gz`, and Flatpak manifest (`com.spencershulem.PrismPlay.yml`) |
| **Windows (x64)** | [GitHub Releases](https://github.com/Spshulem/PrismPlay/releases/latest) | Signed/packaged NSIS Setup `.exe` & Portable `.exe` |
| **Android & Android TV** | [GitHub Releases](https://github.com/Spshulem/PrismPlay/releases/latest) | Signed release `.apk`, Play `.aab`, and debug `.apk` |

---

## Highlights

- **Native 5K / 120Hz / 10-bit HDR Engine (`PrismMedia`)**
  - **Auto Display Match** automatically adapts resolution, refresh rate (up to **120Hz ProMotion** via `CADisplayLink` / `CAFrameRateRange`), and HDR10 dynamically as windows resize or external displays connect.
  - Hardware `VideoToolbox` **HEVC Main10 (`profile-id=2`)**, **AV1**, and **H.264** decoding over both WebRTC (`PrismVideoDecoderFactory`) and direct RTSP/UDP (`PrismDirectVideoDecoder`).
  - `CAMetalLayer` Extended Dynamic Range (`rgba16Float`, `wantsExtendedDynamicRangeContent = true`) + zero-copy `CVMetalTextureCache` + **MetalFX** spatial upscaling.
  - Native Apple `AudioToolbox` Opus audio engine (`PrismOpusAudioPlayer`) alongside WebRTC audio.
- **Unified Input & Haptics (`UnifiedInputHub` + `ControllerHapticsEngine`)**
  - Full `GameController.framework` support (DualSense, Xbox, MFi), `CoreHaptics` controller rumble & adaptive triggers, iPhone Taptic Engine fallback, `GCMouse` relative pointer lock, `GCKeyboard` capture, touch gamepad overlay, and **Voice Dictation-to-Chat (WoW / MMO Mode)** with `/p`, `/g`, `/r`, `/s`, and `Direct` channel prefixes + `Enter → Type → Enter` macro injection.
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

### 1. Apple (iOS, iPadOS, macOS, tvOS, visionOS)

Requires Xcode 16+ (or Xcode 26+ for Liquid Glass SDK) and [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```bash
git clone https://github.com/Spshulem/PrismPlay.git
cd PrismPlay
xcodegen generate
open PrismPlay.xcodeproj
```

Choose `PrismPlayiOS`, `PrismPlayMac`, `PrismPlayTV`, or `PrismPlayVision` (update `DEVELOPMENT_TEAM` in `project.yml` to your own Apple Developer team for physical devices).

Run Swift package unit tests across all core modules:

```bash
for pkg in Packages/*; do swift test --package-path "$pkg"; done
```

---

### 2. Shared Rust Protocol Core (`crates/`)

Powers the Linux, Steam Deck, and Windows desktop clients over stdio JSON-RPC (`prism-core-bridge`):

```bash
cd crates
cargo test --workspace
cargo build --release -p prism-cli
./target/release/prism-core-bridge --self-check
```

---

### 3. Linux, Steam Deck (Gaming Mode), & Windows (`desktop/`)

Requires **Node.js 22+**, **pnpm**, and a built `prism-core-bridge` binary in `crates/target/release/`:

```bash
cd desktop
pnpm install
pnpm run typecheck && pnpm run test && pnpm run build
pnpm run dist:linux   # AppImage, .deb, .tar.gz (Linux / Steam Deck)
pnpm run dist:win     # NSIS Installer & Portable .exe (Windows)
```

For **Steam Deck Gaming Mode**, run `./desktop/scripts/add-to-steam.sh` or add the AppImage / Flatpak ([`desktop/flatpak/com.spencershulem.PrismPlay.yml`](desktop/flatpak/com.spencershulem.PrismPlay.yml)) as a Non-Steam Game with `--fullscreen --steam-deck` (enables 1280×800 90Hz preset, controller spatial D-Pad/stick navigation, and VA-API / Vulkan hardware decode).

---

### 4. Android (`android/`)

Native **Kotlin + Jetpack Compose (Material 3)** client with `MediaCodec` 10-bit HEVC/AV1 inspection, 120Hz/HDR display mode selection, hardware controller (`KeyEvent` / `MotionEvent`) mapping, persistent WebView portals, and Android TV / foldable adaptive navigation:

```bash
cd android
./gradlew testDebugUnitTest assembleDebug
```

---

## License

Released under the **MIT License** — see [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for all MIT / Apache-2.0 / BSD-3 attributions (zero GPL/AGPL dependencies).

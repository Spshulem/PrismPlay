# App Store Submission Checklist (PrismPlay)

This checklist tracks compliance for submitting **PrismPlay** (`com.spencershulem.prismplay`) as a **free, open-source** utility on the Apple App Store (**Spencer Shulem / Context Limit**, Team ID `38HE3W7T5K`).

## 1. Licensing & Binary Purity (Zero GPL/AGPL)
- [x] Root project licensed under **MIT** (`LICENSE`).
- [x] Zero GPL-3.0 / AGPL-3.0 dependencies (`Pylux`, `chiaki-ng`, `moonlight-common-c`, `LunaONE` strictly excluded).
- [x] Only MIT / Apache-2.0 / BSD-3-Clause code and binaries (`LiveKitWebRTC` 150.7871.10) linked.
- [x] Full `THIRD_PARTY_NOTICES.md` included in the app bundle and surfaced in **Settings & About → Open-Source Licenses & Notices**.

## 2. Intellectual Property, Privacy & Guideline 3.1.1 / 5.2.2
- [x] **Neutral Branding:** App name (`PrismPlay`), Universal bundle ID (`com.spencershulem.prismplay`), Option A Optical Glass Prism icon, and provider tiles use neutral descriptors and SF Symbols—no third-party logos or wordmarks.
- [x] **Explicit Unofficial Disclaimer:** Displayed in **Settings & About** and on provider sign-in views.
- [x] **User-Owned Authentication:** All sessions require the user's own accounts/consoles via official OAuth / Device Code / PIN flows. No credential harvesting, no bundled game ROMs or copyrighted art.
- [x] **Privacy Manifest (`App/Resources/PrivacyInfo.xcprivacy`):** Bundled across iOS, macOS, and visionOS targets declaring `CA92.1` (UserDefaults) and `35F9.1` (SystemBootTime).
- [x] **Tip Jar Compliance (3.1.1):** Optional developer tips implemented strictly via Apple StoreKit 2 Consumable IAPs (`com.spencershulem.prismplay.tip.{small,medium,large}`), unlocking no gated features. Local `.storekit` config is excluded from app bundles.

## 3. Platform Entitlements & Info.plist Keys
- [x] Unused `NSMicrophoneUsageDescription` and `com.apple.security.device.audio-input` removed.
- [x] **macOS App Sandbox:** `com.apple.security.app-sandbox`, `com.apple.security.network.client`, `com.apple.security.network.server`, `com.apple.security.device.bluetooth`, `com.apple.security.device.usb`.
- [x] **iOS / iPadOS:** `CADisableMinimumFrameDurationOnPhone = true`, `GCSupportedGameControllers`, `NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`.
- [x] **visionOS:** `GCSupportedGameControllers`, `NSBluetoothAlwaysUsageDescription`, `NSLocalNetworkUsageDescription`, `VisionAppIcon.solidimagestack`.

## 4. Release & Submission Track
- [x] `DEVELOPMENT_TEAM: 38HE3W7T5K` configured across all 3 targets.
- [x] Option A Optical Glass Prism icon compiled cleanly across iOS, macOS, and visionOS.
- [ ] Create `com.spencershulem.prismplay` app record in App Store Connect, upload signed Release `.ipa`, configure 3 StoreKit 2 Consumable Tip IAPs, attach App Store screenshots & Review Demo Notes (including offline Video Lab self-test instructions), and submit.

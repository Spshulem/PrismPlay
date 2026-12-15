# App Store Submission Checklist (PrismPlay)

This checklist tracks compliance for submitting PrismPlay as a **free, open-source** utility on the Apple App Store (macOS, iOS/iPadOS, visionOS).

## 1. Licensing & Binary Purity (Zero GPL/AGPL)
- [x] Root project licensed under **MIT** (`LICENSE`).
- [x] Zero GPL-3.0 / AGPL-3.0 dependencies (`Pylux`, `chiaki-ng`, `moonlight-common-c`, `LunaONE` are strictly excluded).
- [x] Only MIT / Apache-2.0 / BSD-3-Clause code and binaries (`LiveKitWebRTC` 150.7871.10) are linked.
- [x] Full `THIRD_PARTY_NOTICES.md` included in the app bundle and surfaced in **Settings → Open Source Licenses**.

## 2. Intellectual Property & Guideline 5.2.2
- [x] **Neutral Branding:** App name (`PrismPlay`), bundle IDs (`org.prismplay.*`), icons, and provider tiles use SF Symbols and neutral descriptors—no third-party logos, wordmarks, or trademarked UI assets.
- [x] **Explicit Unofficial Disclaimer:** Displayed in Settings and on every provider login card ("Independent, unofficial open-source client. Not affiliated with any cloud gaming or console vendor.").
- [x] **User-Owned Authentication:** All sessions require the user to sign into their own account via official OAuth / Device Code flows. No credential harvesting, no bundled game ROMs or copyrighted art assets shipped in the app binary.

## 3. Guideline 4.7 / Streaming Client Rules
- [x] Acts purely as a remote/cloud video & input client to user-authenticated services (no embedded third-party app store or hidden executable code download).
- [x] Zero in-app monetization / zero paywalls (100% free community client).

## 4. Platform Privacy, Entitlements & Info.plist Keys
- [x] **macOS App Sandbox:** `com.apple.security.app-sandbox`, `com.apple.security.network.client`, `com.apple.security.device.bluetooth`, `com.apple.security.device.usb`.
- [x] **iOS / iPadOS:**
  - `CADisableMinimumFrameDurationOnPhone = true` (required for 120Hz ProMotion frame pacing)
  - `GCSupportedGameControllers` (ExtendedGamepad, MicroGamepad, DirectionalGamepad)
  - `NSBluetoothAlwaysUsageDescription`
  - `NSLocalNetworkUsageDescription`
  - `NSMicrophoneUsageDescription` (optional voice chat)
- [x] **visionOS:**
  - `GCSupportedGameControllers`
  - `NSBluetoothAlwaysUsageDescription`
  - `NSLocalNetworkUsageDescription`
  - `NSMicrophoneUsageDescription`

## 5. Pre-Submission Manual Steps
- [ ] Replace placeholder development Team ID in XcodeGen / Signing & Capabilities with your Apple Developer Team ID.
- [ ] Add final neutral app icon assets for macOS, iOS, and visionOS (`AppIcon.appiconset`).
- [ ] Provide App Review demo notes explaining that reviewers may test the local **Video Lab 5K/120Hz HDR & Controller Self-Test** immediately without external accounts, or sign in with standard provider accounts.

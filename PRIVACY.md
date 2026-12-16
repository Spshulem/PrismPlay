# Privacy Policy for PrismPlay

**Last updated:** December 16, 2026  
**Developer:** Spencer Shulem · Context Limit

PrismPlay is a free, open-source cloud and remote game streaming client built for iOS, iPadOS, macOS, and visionOS. **We do not collect, store, track, sell, or share any of your personal data.**

---

## 1. Zero Data Collection & Zero Telemetry

- PrismPlay has **no backend servers**, **no user accounts of its own**, **no analytics**, **no crash-reporting SDKs**, **no advertising SDKs**, and **no behavioral tracking**.
- All settings, recently played shortcuts, pinned favorites, and optional Tip Jar counts stay strictly on your device using standard Apple `UserDefaults`.

## 2. Credentials & Streaming Connections

- When you sign in to a third-party cloud gaming service (such as GeForce NOW, Xbox Cloud Gaming, Boosteroid, or Amazon Luna) or pair with your own PlayStation 5 / PlayStation 4 console or local PC:
  - Authentication happens directly between your device and the service or console you chose.
  - OAuth tokens, cookies (inside Apple's standard WebKit data store for Web Portal mode), and console pairing keys are stored **locally on your device** (including **Apple Keychain** for sensitive tokens and keys) and are never transmitted to Context Limit or any intermediary server.
  - PrismPlay does not host, bundle, resell, or inspect your games or streams.

## 3. System Permissions Used

- **Bluetooth (`NSBluetoothAlwaysUsageDescription`):** Used solely to connect wireless game controllers (DualSense, Xbox, MFi) and deliver hardware controller haptics.
- **Local Network (`NSLocalNetworkUsageDescription`):** Used solely to discover and stream from your own PlayStation consoles or local gaming PCs on your home LAN.

## 4. In-App Purchases (Optional Tip Jar)

- Every feature of PrismPlay is 100% free.
- If you choose to leave an optional tip, the transaction is processed directly by **Apple via StoreKit (In-App Purchase)**. Context Limit never sees or stores your payment card details or billing address.

## 5. Optional In-App Feedback

- Submitting feedback via **Settings & About → Send Feedback** (or **Help → Send Feedback…** on macOS) is **100% optional and strictly user-initiated**.
- When you press **Send**, PrismPlay transmits only the category, related streaming service (if chosen), your message, any optional name/reply-to email you entered, and non-personal app/device info (if enabled, such as app version, OS version, and stream quality preset) to Context Limit's **BuildBetter** workspace via `contextlimit.llc`.
- In-app feedback never transmits streaming account tokens, cookies, console pairing keys, or automatic background telemetry.

## 6. Third-Party Services

When you connect to an external cloud streaming platform or open an external link, that platform's own privacy policy governs the data exchanged directly between your device and their servers.

## 7. Contact & Questions

For privacy questions or bug reports, use **Send Feedback** inside the app or open an issue on the public GitHub repository:  
https://github.com/Spshulem/PrismPlay/issues

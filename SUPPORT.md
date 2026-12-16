# PrismPlay Support Guide

Welcome to **PrismPlay** — the free, open-source native Swift 6 cloud and remote game streaming client for **iOS, iPadOS, macOS, and visionOS**.

- **Source Code:** https://github.com/Spshulem/PrismPlay
- **Bug Reports & Feature Requests:** https://github.com/Spshulem/PrismPlay/issues
- **Privacy Policy:** [PRIVACY.md](PRIVACY.md)

---

## Quick Start

### 1. Cloud PC & Cloud Console Providers
1. Open a provider from the **Home Hub** or **Providers** tab.
2. Choose **Sign In** (OAuth / Device Code) to browse your native library, or switch to the built-in **Web Portal** mode to log in directly with persistent session cookies and fullscreen controller support.
3. By default, **Auto (Display Match)** automatically matches your active screen resolution and refresh rate (up to 5K and 120Hz ProMotion on supported devices and tiers) with HDR10 when supported. You can tune presets anytime in **5K / HDR Video Lab**.

### 2. Local PlayStation Remote Play (PS5 / PS4)
1. Ensure your iPhone/iPad/Mac and console are on the same local network (or reachable via WAN), and enable **Remote Play** on your console (**Settings → System → Remote Play**).
2. In PrismPlay (**Remote Console (PS)**), tap **Discover** or add your console's IP manually.
3. Choose **Link Account** to sign into PSN if prompted for your Account ID, grab the **8-digit pairing code** shown under **Link Device** on your console, and enter it in PrismPlay's **Pair** sheet.

### 3. Testing Hardware Without Signing In
Open **5K / HDR Video Lab** and tap **Run 5K/120Hz HDR & Controller Self-Test** to verify Metal HDR rendering, frame pacing, and wireless controller rumble/haptics locally.

---

## Reporting an Issue

Please include your device model, OS version, provider/console type, and steps to reproduce at:  
https://github.com/Spshulem/PrismPlay/issues

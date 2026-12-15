# PrismPlay Clean-Room Architecture Status (v1.0 Complete)

All planned clean-room MIT and Apache-2.0 milestones are implemented with zero GPL/AGPL dependencies:

| Module | License | Transport & Media |
| --- | --- | --- |
| `PrismCore` | MIT | Provider protocols, Host management, 5K/120Hz/HDR10 config |
| `PrismMedia` | MIT | VideoToolbox HEVC Main10 / AV1 / H.264 + Metal EDR + MetalFX + CoreHaptics + WebRTC Stats Poller |
| `ProviderGFN` | MIT | Allowlisted Loopback PKCE + Steam Deck Device Code, CloudMatch, WebRTC & Direct NVST (`:322`) |
| `ProviderXbox` | MIT | Microsoft Device Code, XBL/XSTS/GSSV Cloud & Remote Play WebRTC |
| `ProviderBoosteroid` | Apache-2.0 | OpenStroid AndroidTV QR sync, Gateway WebSocket, WebRTC + ClientDataChannel |
| `ProviderMoonlight` | MIT | Bonjour `_nvstream._tcp`, CommonCrypto AES-128-ECB PIN pairing, Self-signed TLS, RTSP/UDP + WoL |
| `ProviderPlayStation` | MIT | PSN PKCE + Basic Auth, POSIX UDP `9302`/`987` discovery & `WAKEUP`, 8-digit PIN, PS Plus Cloud |
| `ProviderLuna` | MIT | Amazon LWA PKCE & Device Code, Luna WebRTC signaling |

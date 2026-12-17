# Third-Party Notices & Attributions

PrismPlay is 100% permissively licensed (MIT / Apache-2.0 / BSD-3-Clause) with **zero GPL or AGPL code**, making it eligible for free App Store distribution and open-source community contributions.

---

## 1. CloudNow (owenselles/CloudNow)
- **License:** MIT License
- **Repository:** https://github.com/owenselles/CloudNow
- **Usage in PrismPlay:** Adapted MIT-licensed GeForce NOW OAuth/PKCE & Device Flow, CloudMatch session allocation, WebSocket signaling, SDP Main10/AV1/Multiopus munging, VideoToolbox H.265 Main10 & AV1 decoders, binary DataChannel input encoding, and haptics decoding.

## 2. Starfold (JarvanSun/Starfold)
- **License:** MIT License
- **Repository:** https://github.com/JarvanSun/Starfold
- **Usage in PrismPlay:** Adapted MIT-licensed Microsoft OAuth Device Code flow, Xbox Live / XSTS / GSSV token exchange, xCloud & xHome session/catalog protocols, binary Xbox InputReport & vibration packet codecs, and Metal YUV/PQ tone-mapping shaders.

## 3. OpenNOW-Mac (OpenCloudGaming/OpenNOW-Mac)
- **License:** MIT License
- **Repository:** https://github.com/OpenCloudGaming/OpenNOW-Mac
- **Usage in PrismPlay:** Architectural reference for macOS MetalFX spatial upscaling, pointer-lock coordination, and direct NVST RTSP-over-WebSocket (`GET /rtsp`) + `0x4753` ("GS") RTP frame depacketization.

## 4. OpenStroid (OpenCloudGaming/OpenStroid)
- **License:** Apache License 2.0
- **Repository:** https://github.com/OpenCloudGaming/OpenStroid
- **Usage in PrismPlay:** Clean-room Apache-2.0 Swift port powering `ProviderBoosteroid` (AndroidTV QR sync auth, installed/search game catalog, gateway latency selection, session enqueue/start, and WebRTC `/api/call` + `ClientDataChannel` input).

## 5. Ignite (`lucasdcampos/ignite`)
- **License:** MIT License (Copyright © 2026 Lucas M. Campos)
- **Repository:** https://github.com/lucasdcampos/ignite
- **Usage in PrismPlay:** Reference MIT specification for PS5 Remote Play (`PSRegistrationClient`, `PSRpCipher`, `PSGkCrypt` + `PSGHash`, Takion v12 framing, Cauchy Reed–Solomon FEC, Opus audio redundancy, and DualSense feedback encoding), plus the embedded `rpcrypt-tables.bin` lookup tables.

## 6. Clean-Room MIT Protocol Modules (Authored Original Code for PrismPlay)
- **`ProviderMoonlight`:** 100% original MIT implementation of `_nvstream._tcp` Bonjour discovery, `/serverinfo` XML, `CommonCrypto` AES-128-ECB + SHA-256 PIN pairing, `/applist` & `/launch` orchestration, RTSP/UDP RTP transport, and ENet-style binary input. Zero GPL code (`moonlight-common-c` not linked or copied).
- **`ProviderPlayStation`:** 100% original Swift 6 MIT implementation of PSN PKCE OAuth, UDP `SRCH` / `WAKEUP` LAN discovery, encrypted `/sie/ps5/rp/sess/rgst` pairing, `/sie/ps5/rp/sess/init` + `ctrl`, Takion v12 (`BIG`/`BANG`, secp256k1 ECDH, `PSGkCrypt`), Cauchy FEC video + native AudioToolbox Opus audio, DualSense feedback/rumble, and PS Plus catalog parsing. Zero AGPL code (`chiaki-ng` not linked or copied).
- **`ProviderLuna`:** Full-screen Web Portal integration for Amazon Luna. Zero GPL code.

## 7. LiveKit WebRTC XCFramework (livekit/webrtc-xcframework)
- **License:** BSD-3-Clause License (WebRTC) / Apache-2.0 (LiveKit packaging)
- **Repository:** https://github.com/livekit/webrtc-xcframework
- **Pinned Version:** `150.7871.10`
- **Usage in PrismPlay:** Cross-platform `LiveKitWebRTC` binary framework providing WebRTC transport across macOS, iOS, iPadOS, and visionOS.

## 8. Cross-Platform Rust, Desktop, & Android Open-Source Dependencies
- **Rust (`crates/`):** MIT / Apache-2.0 crates only (`serde`, `serde_json`, `tokio`, `reqwest` with `rustls`, `base64`, `sha2`, `rand`, `uuid`, `url`, `chrono`, `thiserror`, `directories`).
- **Desktop (`desktop/`):** MIT / Apache-2.0 / ISC runtime dependencies (`electron`, `react`, `react-dom`, `lucide-react`, `vite`, `vitest`).
- **Android (`android/`):** Apache-2.0 AndroidX Jetpack Compose, Material 3, OkHttp, Coil, Kotlinx Serialization, Kotlinx Coroutines, and AndroidX Browser/WebKit libraries.

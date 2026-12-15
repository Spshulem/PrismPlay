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

## 5. Clean-Room MIT Protocol Modules (Authored Original Code for PrismPlay)
- **`ProviderMoonlight`:** 100% original MIT implementation of `_nvstream._tcp` Bonjour discovery, `/serverinfo` XML, `CommonCrypto` AES-128-ECB + SHA-256 PIN pairing, `/applist` & `/launch` orchestration, RTSP/UDP RTP transport, and ENet-style binary input. Zero GPL code (`moonlight-common-c` not linked or copied).
- **`ProviderPlayStation`:** 100% original MIT implementation of PSN PKCE OAuth, UDP `SRCH` / `WAKEUP` LAN discovery, 8-digit PIN registration, `/sce/rp/session` + `PrismDirectVideoDecoder` video, DualSense HID/rumble codecs, and PS Plus Cloud client. Zero AGPL code (`chiaki-ng` not linked or copied).
- **`ProviderLuna`:** 100% original MIT implementation of Amazon LWA PKCE & Device Code auth, catalog/session allocation, and `LiveKitWebRTC` + `LunaInputCodec`. Zero GPL code.

## 6. LiveKit WebRTC XCFramework (livekit/webrtc-xcframework)
- **License:** BSD-3-Clause License (WebRTC) / Apache-2.0 (LiveKit packaging)
- **Repository:** https://github.com/livekit/webrtc-xcframework
- **Pinned Version:** `150.7871.10`
- **Usage in PrismPlay:** Cross-platform `LiveKitWebRTC` binary framework providing WebRTC transport across macOS, iOS, iPadOS, and visionOS.

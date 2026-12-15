# PrismPlay Clean-Room Protocol Roadmap

All protocol implementations in PrismPlay are written under **MIT / Apache-2.0** licenses so the entire repository can ship cleanly on the Apple App Store without GPL/AGPL license conflicts.

## Milestone 1 (Current)
- **`PrismCore`**: Provider-agnostic contracts, 5K/120Hz/10-bit HDR quality config, Keychain credential store, telemetry models.
- **`PrismMedia`**: VideoToolbox HEVC Main10 (`profile-id=2`) & hardware AV1 decoders, `CAMetalLayer` `rgba16Float` EDR/PQ/HLG shaders, MetalFX spatial upscaling, 120Hz display link pacing, `GameController` + `CoreHaptics` + mouse pointer lock + virtual touch overlay, and local **5K/120Hz HDR Self-Test**.
- **`ProviderGFN`** *(MIT — adapted from CloudNow)*: PKCE OAuth & Device Code auth, CloudMatch `/v2/session` allocation (up to 5120×2880 @ 120Hz HDR10), WebSocket signaling, SDP Main10/AV1/Multiopus negotiation, binary input & haptics.
- **`ProviderXbox`** *(MIT — adapted from Starfold)*: Microsoft Device Code OAuth, XBL/XSTS/GSSV auth, xCloud & xHome catalog/console discovery, WebRTC transport, binary gamepad & vibration feedback.

## Milestone 2 — Boosteroid & Clean-Room Local PC Streaming
- **Boosteroid (`ProviderBoosteroid`)**: Port Apache-2.0 `OpenCloudGaming/OpenStroid` auth, session broker, and WebRTC data-channel input protocol to native Swift 6.
- **Local PC Streaming (`ProviderMoonlight`)**: Clean-room MIT implementation of RTSP/HTTP pairing + ENet control + RTP video/audio compatible with Sunshine / Apollo hosts (built strictly from protocol specifications, zero GPL `moonlight-common-c` code).

## Milestone 3 — Clean-Room PlayStation Remote & Cloud + Amazon Luna
- **Console Remote & Cloud (`ProviderPlayStation`)**: Clean-room MIT implementation of PSN OAuth, local/WAN console discovery & wakeup, encrypted UDP H.265/HEVC + DualSense HID transport, and PS Plus Premium cloud blade allocation (zero AGPL `Pylux`/`chiaki-ng` code).
- **Amazon Luna (`ProviderLuna`)**: Clean-room MIT Amazon OAuth / device code + WebRTC SDP/input channel client (zero GPL `LunaONE` code).

## Milestone 4 — Native NVIDIA NVST Transport (Optional)
- Integrate MIT `OpenNOW-Mac` native NVST/UDP/FEC/Bifrost-Free transport alongside WebRTC for ultra-low-latency direct rig connections where available.

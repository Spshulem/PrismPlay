use prism_core::feedback::{submit_feedback, FeedbackSubmission};
use prism_core::gfn::auth::{
    adopt_portal_token, await_loopback_code, bind_loopback_listener, build_authorize_url,
    exchange_code_for_tokens, generate_pkce,
};
use prism_core::gfn::catalog::fetch_catalog;
use prism_core::gfn::cloudmatch::{
    allocate_session, claim_session, fetch_server_info, poll_session, stop_session,
    GfnSessionAllocation,
};
use prism_core::gfn::input::{
    encode_gamepad, encode_keyboard_event, encode_mouse_event, encode_text_to_key_events,
};
use prism_core::gfn::sdp::{inject_bitrate_kbps, normalize_remote_offer, prefer_codec};
use prism_core::gfn::GFNEndpoints;
use prism_core::models::{
    CatalogItem, GameProfileOverride, GamepadInputState, KeyboardInputEvent, ManualHostEntry,
    MouseInputEvent, PrismSyncBundle, ProviderDescriptor, StreamQualityConfig, StreamVideoCodec,
};
use prism_core::moonlight::{
    encode_gamepad as encode_moonlight_gamepad, encode_keyboard as encode_moonlight_keyboard,
    encode_mouse as encode_moonlight_mouse, launch_app as moonlight_launch_app,
    start_video_relay as moonlight_start_video_relay,
};
use prism_core::network::{discover_ps_consoles, query_moonlight_host, send_ps_wakeup, send_wol};
use prism_core::playstation::{
    encode_dualsense_input, probe_console_session as ps_probe_console,
    start_video_relay as ps_start_video_relay,
};
use prism_core::storage::LocalStore;
use prism_core::xbox::{
    acquire_streaming_context, control_authorization_json, decode_vibration_packet,
    encode_gamepad_report, exchange_ice, exchange_sdp, fetch_cloud_catalog, fetch_consoles,
    gamepad_changed_json, poll_device_code_sign_in, poll_session_provisioned,
    start_device_code_sign_in, start_session, XboxOffering,
};
use std::sync::Arc;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader};
use tokio::sync::mpsc;

#[derive(Deserialize)]
struct RpcRequest {
    id: Value,
    method: String,
    #[serde(default)]
    params: Value,
}

#[derive(Serialize)]
struct RpcResponse {
    id: Value,
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    result: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<String>,
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.iter().any(|a| a == "--version") {
        println!("prism-core-bridge {}", env!("CARGO_PKG_VERSION"));
        return;
    }
    if args.iter().any(|a| a == "--self-check") {
        let descriptors = ProviderDescriptor::all_descriptors();
        let quality = StreamQualityConfig::steam_deck_preset();
        let pkt = encode_gamepad(
            GamepadInputState {
                controller_index: 0,
                buttons: 0x1000,
                left_trigger: 1.0,
                right_trigger: 0.0,
                left_stick_x: 0.0,
                left_stick_y: 0.0,
                right_stick_x: 0.0,
                right_stick_y: 0.0,
            },
            1,
            3,
            1000,
        );
        println!(
            "{}",
            json!({
                "ok": true,
                "version": env!("CARGO_PKG_VERSION"),
                "providerCount": descriptors.len(),
                "steamDeckPreset": quality.effective_dimensions(),
                "nvstPacketBytes": pkt.len()
            })
        );
        return;
    }

    if !args.iter().any(|a| a == "--stdio-rpc") {
        eprintln!("Usage: prism-core-bridge [--stdio-rpc | --self-check | --version]");
        std::process::exit(2);
    }

    let store = Arc::new(LocalStore::default_store().expect("failed to initialize PrismPlay config dir"));
    let client = reqwest::Client::builder()
        .user_agent(GFNEndpoints::USER_AGENT)
        .danger_accept_invalid_certs(true)
        .build()
        .expect("failed to construct reqwest client");

    let stdin = tokio::io::stdin();
    let mut lines = BufReader::new(stdin).lines();
    let (out_tx, mut out_rx) = mpsc::channel::<String>(128);

    let writer = tokio::spawn(async move {
        let mut stdout = tokio::io::stdout();
        while let Some(line) = out_rx.recv().await {
            if stdout.write_all(line.as_bytes()).await.is_err() {
                break;
            }
            if stdout.flush().await.is_err() {
                break;
            }
        }
    });

    while let Ok(Some(line)) = lines.next_line().await {
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        match serde_json::from_str::<RpcRequest>(trimmed) {
            Ok(req) => {
                let store = Arc::clone(&store);
                let client = client.clone();
                let out_tx = out_tx.clone();
                tokio::spawn(async move {
                    let resp = match handle_rpc(&store, &client, &req.method, req.params).await {
                        Ok(result) => RpcResponse {
                            id: req.id,
                            ok: true,
                            result: Some(result),
                            error: None,
                        },
                        Err(err) => RpcResponse {
                            id: req.id,
                            ok: false,
                            result: None,
                            error: Some(err),
                        },
                    };
                    if let Ok(mut encoded) = serde_json::to_string(&resp) {
                        encoded.push('\n');
                        let _ = out_tx.send(encoded).await;
                    }
                });
            }
            Err(err) => {
                let resp = RpcResponse {
                    id: Value::Null,
                    ok: false,
                    result: None,
                    error: Some(format!("Invalid JSON-RPC request: {err}")),
                };
                if let Ok(mut encoded) = serde_json::to_string(&resp) {
                    encoded.push('\n');
                    let _ = out_tx.send(encoded).await;
                }
            }
        }
    }

    drop(out_tx);
    let _ = writer.await;
}

async fn handle_rpc(
    store: &LocalStore,
    client: &reqwest::Client,
    method: &str,
    params: Value,
) -> Result<Value, String> {
    match method {
        "health" => Ok(json!({
            "ok": true,
            "version": env!("CARGO_PKG_VERSION"),
            "os": std::env::consts::OS,
            "arch": std::env::consts::ARCH,
            "steamDeck": std::env::var("SteamDeck").as_deref() == Ok("1")
                || std::env::var("GAMESCOPE_WAYLAND_DISPLAY").is_ok(),
            "gfnSignedIn": store.load_gfn_tokens().is_some(),
            "xboxSignedIn": store.load_xbox_account().is_some(),
        })),
        "list_providers" => Ok(json!(ProviderDescriptor::all_descriptors())),
        "load_state" => {
            let mut state = store.load_state();
            if let Some(w) = params.get("displayWidth").and_then(|v| v.as_u64()) {
                state.quality.display_native_width = w as u32;
            }
            if let Some(h) = params.get("displayHeight").and_then(|v| v.as_u64()) {
                state.quality.display_native_height = h as u32;
            }
            Ok(json!({
                "state": state,
                "gfnSignedIn": store.load_gfn_tokens().is_some(),
                "xboxSignedIn": store.load_xbox_account().is_some()
            }))
        }
        "save_quality" => {
            let quality: StreamQualityConfig =
                serde_json::from_value(params).map_err(|e| e.to_string())?;
            let mut state = store.load_state();
            state.quality = quality;
            store.save_state(&state).map_err(|e| e.to_string())?;
            Ok(json!({ "saved": true }))
        }
        "save_favorites" => {
            let favorites: Vec<CatalogItem> =
                serde_json::from_value(params).map_err(|e| e.to_string())?;
            let mut state = store.load_state();
            state.favorites = favorites;
            store.save_state(&state).map_err(|e| e.to_string())?;
            Ok(json!({ "saved": true }))
        }
        "save_recents" => {
            let recents: Vec<CatalogItem> =
                serde_json::from_value(params).map_err(|e| e.to_string())?;
            let mut state = store.load_state();
            state.recents = recents;
            store.save_state(&state).map_err(|e| e.to_string())?;
            Ok(json!({ "saved": true }))
        }
        "save_hosts" => {
            let hosts: Vec<ManualHostEntry> =
                serde_json::from_value(params).map_err(|e| e.to_string())?;
            let mut state = store.load_state();
            state.hosts = hosts;
            store.save_state(&state).map_err(|e| e.to_string())?;
            Ok(json!({ "saved": true }))
        }
        "gfn_adopt_token" => {
            let jwt = params
                .get("jwt")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing jwt".to_string())?;
            let existing = store.load_gfn_tokens();
            if let Some(tokens) = adopt_portal_token(jwt, existing.as_ref()) {
                store.save_gfn_tokens(&tokens).map_err(|e| e.to_string())?;
                return Ok(json!({ "signedIn": true, "displayName": tokens.display_name }));
            }
            Ok(json!({ "signedIn": false }))
        }
        "gfn_sign_out" => {
            store.delete_gfn_tokens().map_err(|e| e.to_string())?;
            Ok(json!({ "signedIn": false }))
        }
        "gfn_start_oauth" => {
            let pkce = generate_pkce();
            let (listener, port) = bind_loopback_listener().await.map_err(|e| e.to_string())?;
            let redirect_uri = format!("http://localhost:{port}");
            let state = format!("prism-{}", std::process::id());
            let nonce = format!("nonce-{}", chrono::Utc::now().timestamp_millis());
            let client_id = if params.get("steamDeck").and_then(|v| v.as_bool()) == Some(true) {
                GFNEndpoints::STEAM_DECK_CLIENT_ID
            } else {
                GFNEndpoints::CLIENT_ID
            };
            let auth_url = build_authorize_url(
                &redirect_uri,
                &pkce,
                &state,
                &nonce,
                GFNEndpoints::DEFAULT_IDP_ID,
                client_id,
            )
            .map_err(|e| e.to_string())?;

            if params.get("awaitCallback").and_then(|v| v.as_bool()) == Some(false) {
                return Ok(json!({ "authorizeUrl": auth_url, "redirectUri": redirect_uri }));
            }

            let code = await_loopback_code(listener, &state)
                .await
                .map_err(|e| e.to_string())?;
            let tokens = exchange_code_for_tokens(
                client,
                &code,
                &redirect_uri,
                &pkce.verifier,
                GFNEndpoints::DEFAULT_STREAMING_URL,
                client_id,
                GFNEndpoints::DEFAULT_IDP_ID,
            )
            .await
            .map_err(|e| e.to_string())?;
            store.save_gfn_tokens(&tokens).map_err(|e| e.to_string())?;
            Ok(json!({
                "signedIn": true,
                "authorizeUrl": auth_url,
                "displayName": tokens.display_name
            }))
        }
        "gfn_fetch_catalog" => {
            let tokens = store
                .load_gfn_tokens()
                .ok_or_else(|| "Not signed in to GeForce NOW".to_string())?;
            let device_id = store.device_id();
            let vpc_id = match fetch_server_info(
                client,
                &tokens.streaming_base_url,
                tokens.service_token(),
                &device_id,
            )
            .await
            {
                Ok(info) => info.vpc_id.unwrap_or_else(|| "GFN-PC".into()),
                Err(_) => "GFN-PC".into(),
            };
            let query = params.get("query").and_then(|v| v.as_str());
            let items = fetch_catalog(client, tokens.service_token(), &device_id, &vpc_id, query)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(items))
        }
        "gfn_allocate_session" => {
            let tokens = store
                .load_gfn_tokens()
                .ok_or_else(|| "Not signed in to GeForce NOW".to_string())?;
            let app_id = params
                .get("appId")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing appId".to_string())?;
            let state = store.load_state();
            let device_id = store.device_id();
            let client_id = tokens
                .auth_client_id
                .as_deref()
                .unwrap_or(GFNEndpoints::GFN_CLIENT_ID);
            let alloc = allocate_session(
                client,
                &tokens.streaming_base_url,
                tokens.service_token(),
                app_id,
                &state.quality,
                &device_id,
                client_id,
            )
            .await
            .map_err(|e| e.to_string())?;
            Ok(json!(alloc))
        }
        "gfn_poll_session" => {
            let tokens = store
                .load_gfn_tokens()
                .ok_or_else(|| "Not signed in to GeForce NOW".to_string())?;
            let current: GfnSessionAllocation =
                serde_json::from_value(params.get("allocation").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let next = poll_session(client, &current, tokens.service_token())
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(next))
        }
        "gfn_claim_session" => {
            let tokens = store
                .load_gfn_tokens()
                .ok_or_else(|| "Not signed in to GeForce NOW".to_string())?;
            let current: GfnSessionAllocation =
                serde_json::from_value(params.get("allocation").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let app_id = params.get("appId").and_then(|v| v.as_str()).unwrap_or("");
            let next = claim_session(client, &current, app_id, tokens.service_token())
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(next))
        }
        "gfn_stop_session" => {
            if let Some(tokens) = store.load_gfn_tokens() {
                if let Ok(alloc) = serde_json::from_value::<GfnSessionAllocation>(
                    params.get("allocation").cloned().unwrap_or(Value::Null),
                ) {
                    let _ = stop_session(client, &alloc, tokens.service_token()).await;
                }
            }
            Ok(json!({ "stopped": true }))
        }
        "gfn_munge_sdp" => {
            let sdp = params
                .get("sdp")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing sdp".to_string())?;
            let codec: StreamVideoCodec = params
                .get("codec")
                .and_then(|v| serde_json::from_value(v.clone()).ok())
                .unwrap_or(StreamVideoCodec::Auto);
            let prefer_hdr = params
                .get("preferHdr10")
                .and_then(|v| v.as_bool())
                .unwrap_or(true);
            let bitrate_kbps = params
                .get("bitrateKbps")
                .and_then(|v| v.as_u64())
                .unwrap_or(75_000) as u32;
            let step1 = normalize_remote_offer(sdp);
            let step2 = prefer_codec(&step1, codec, prefer_hdr);
            let step3 = inject_bitrate_kbps(&step2, bitrate_kbps);
            Ok(json!({ "sdp": step3 }))
        }
        "gfn_encode_gamepad" => {
            let input: GamepadInputState =
                serde_json::from_value(params.get("state").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let seq = params.get("sequence").and_then(|v| v.as_u64()).unwrap_or(1) as u16;
            let ver = params
                .get("protocolVersion")
                .and_then(|v| v.as_u64())
                .unwrap_or(3) as u16;
            let ts = (chrono::Utc::now().timestamp_micros()).max(0) as u64;
            let bytes = encode_gamepad(input, seq, ver, ts);
            Ok(json!({ "bytes": bytes }))
        }
        "gfn_encode_mouse" => {
            let event: MouseInputEvent =
                serde_json::from_value(params.get("event").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let ver = params.get("protocolVersion").and_then(|v| v.as_u64()).unwrap_or(3) as u16;
            let ts = (chrono::Utc::now().timestamp_micros()).max(0) as u64;
            Ok(json!({ "bytes": encode_mouse_event(event, ver, ts) }))
        }
        "gfn_encode_keyboard" => {
            let event: KeyboardInputEvent =
                serde_json::from_value(params.get("event").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let ver = params.get("protocolVersion").and_then(|v| v.as_u64()).unwrap_or(3) as u16;
            let ts = (chrono::Utc::now().timestamp_micros()).max(0) as u64;
            Ok(json!({ "bytes": encode_keyboard_event(event, ver, ts) }))
        }
        "gfn_encode_text" => {
            let text = params.get("text").and_then(|v| v.as_str()).unwrap_or("");
            let enter_before = params.get("pressEnterBefore").and_then(|v| v.as_bool()).unwrap_or(false);
            let enter_after = params.get("pressEnterAfter").and_then(|v| v.as_bool()).unwrap_or(true);
            let ver = params.get("protocolVersion").and_then(|v| v.as_u64()).unwrap_or(3) as u16;
            let ts = (chrono::Utc::now().timestamp_micros()).max(0) as u64;
            let packets = encode_text_to_key_events(text, enter_before, enter_after, ver, ts);
            Ok(json!({ "packets": packets }))
        }
        "xbox_encode_gamepad" => {
            let input: GamepadInputState =
                serde_json::from_value(params.get("state").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let seq = params.get("sequence").and_then(|v| v.as_u64()).unwrap_or(1) as u32;
            let ts = params.get("timestampMs").and_then(|v| v.as_f64()).unwrap_or(0.0);
            Ok(json!({ "bytes": encode_gamepad_report(input, seq, ts) }))
        }
        "xbox_decode_vibration" => {
            let bytes: Vec<u8> =
                serde_json::from_value(params.get("bytes").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            Ok(json!({ "command": decode_vibration_packet(&bytes) }))
        }
        "xbox_control_messages" => {
            let idx = params.get("controllerIndex").and_then(|v| v.as_u64()).unwrap_or(0) as u8;
            Ok(json!({
                "authJson": control_authorization_json(),
                "gamepadAddedJson": gamepad_changed_json(idx, true)
            }))
        }
        "xbox_start_device_code" => {
            let prompt = start_device_code_sign_in(client)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(prompt))
        }
        "xbox_poll_device_code" => {
            let device_code = params
                .get("deviceCode")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing deviceCode".to_string())?;
            let account = poll_device_code_sign_in(client, device_code)
                .await
                .map_err(|e| e.to_string())?;
            store.save_xbox_account(&account).map_err(|e| e.to_string())?;
            Ok(json!(account))
        }
        "xbox_sign_out" => {
            store.delete_xbox_account().map_err(|e| e.to_string())?;
            Ok(json!({ "signedIn": false }))
        }
        "xbox_fetch_catalog" => {
            let mut account = store
                .load_xbox_account()
                .ok_or_else(|| "Not signed in to Xbox".to_string())?;
            let (ctx, dirty) = acquire_streaming_context(client, &mut account, XboxOffering::Xgpuweb)
                .await
                .map_err(|e| e.to_string())?;
            if dirty {
                let _ = store.save_xbox_account(&account);
            }
            let query = params.get("query").and_then(|v| v.as_str());
            let items = fetch_cloud_catalog(client, &ctx, query)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(items))
        }
        "xbox_fetch_consoles" => {
            let mut account = store
                .load_xbox_account()
                .ok_or_else(|| "Not signed in to Xbox".to_string())?;
            let (ctx, dirty) = acquire_streaming_context(client, &mut account, XboxOffering::Xhome)
                .await
                .map_err(|e| e.to_string())?;
            if dirty {
                let _ = store.save_xbox_account(&account);
            }
            let items = fetch_consoles(client, &ctx)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(items))
        }
        "xbox_start_session" => {
            let mut account = store
                .load_xbox_account()
                .ok_or_else(|| "Not signed in to Xbox".to_string())?;
            let is_remote = params.get("isRemote").and_then(|v| v.as_bool()) == Some(true);
            let offering = if is_remote { XboxOffering::Xhome } else { XboxOffering::Xgpuweb };
            let (ctx, dirty) = acquire_streaming_context(client, &mut account, offering)
                .await
                .map_err(|e| e.to_string())?;
            if dirty {
                let _ = store.save_xbox_account(&account);
            }
            let kind = if is_remote { "home" } else { "cloud" };
            let title_id = params.get("titleId").and_then(|v| v.as_str());
            let console_id = params.get("consoleId").and_then(|v| v.as_str());
            let session_url = start_session(client, &ctx, kind, title_id, console_id)
                .await
                .map_err(|e| e.to_string())?;
            poll_session_provisioned(client, &ctx, &session_url)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "sessionUrl": session_url, "context": ctx }))
        }
        "xbox_exchange_sdp" => {
            let ctx: prism_core::xbox::XboxStreamingContext =
                serde_json::from_value(params.get("context").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let session_url = params
                .get("sessionUrl")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing sessionUrl".to_string())?;
            let offer_sdp = params
                .get("offerSdp")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing offerSdp".to_string())?;
            let answer_sdp = exchange_sdp(client, &ctx, session_url, offer_sdp)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "sdp": answer_sdp }))
        }
        "xbox_exchange_ice" => {
            let ctx: prism_core::xbox::XboxStreamingContext =
                serde_json::from_value(params.get("context").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let session_url = params
                .get("sessionUrl")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing sessionUrl".to_string())?;
            let candidates = params
                .get("candidates")
                .and_then(|v| v.as_array())
                .cloned()
                .unwrap_or_default();
            let remote = exchange_ice(client, &ctx, session_url, candidates)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "candidates": remote }))
        }
        "discover_ps_consoles" => {
            let timeout_ms = params.get("timeoutMs").and_then(|v| v.as_u64()).unwrap_or(1400);
            let consoles = discover_ps_consoles(timeout_ms).await;
            Ok(json!(consoles))
        }
        "wake_ps_console" => {
            let address = params
                .get("address")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing address".to_string())?;
            let credential_id = params
                .get("credentialId")
                .and_then(|v| v.as_str())
                .unwrap_or("");
            let is_ps5 = params.get("isPs5").and_then(|v| v.as_bool()).unwrap_or(true);
            send_ps_wakeup(address, credential_id, is_ps5)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "sent": true }))
        }
        "moonlight_query_host" => {
            let address = params
                .get("address")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing address".to_string())?;
            let port = params.get("port").and_then(|v| v.as_u64()).unwrap_or(47989) as u16;
            let (info, apps) = query_moonlight_host(client, address, port)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "info": info, "apps": apps }))
        }
        "moonlight_launch_app" => {
            let address = params
                .get("address")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing address".to_string())?;
            let port = params.get("port").and_then(|v| v.as_u64()).unwrap_or(47989) as u16;
            let app_id = params.get("appId").and_then(|v| v.as_str()).unwrap_or("0");
            let state = store.load_state();
            let unique_id = store.device_id();
            let res = moonlight_launch_app(client, address, port, app_id, &unique_id, &state.quality)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(res))
        }
        "moonlight_encode_gamepad" => {
            let input: GamepadInputState =
                serde_json::from_value(params.get("state").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            Ok(json!({ "bytes": encode_moonlight_gamepad(input) }))
        }
        "moonlight_encode_mouse" => {
            let event: MouseInputEvent =
                serde_json::from_value(params.get("event").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            Ok(json!({ "bytes": encode_moonlight_mouse(event) }))
        }
        "moonlight_encode_keyboard" => {
            let event: KeyboardInputEvent =
                serde_json::from_value(params.get("event").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            Ok(json!({ "bytes": encode_moonlight_keyboard(event) }))
        }
        "moonlight_start_video_relay" => {
            let port = params.get("port").and_then(|v| v.as_u64()).unwrap_or(0) as u16;
            let ws_url = moonlight_start_video_relay(port)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "wsUrl": ws_url }))
        }
        "ps_start_video_relay" => {
            let port = params.get("port").and_then(|v| v.as_u64()).unwrap_or(0) as u16;
            let ws_url = ps_start_video_relay(port)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "wsUrl": ws_url }))
        }
        "ps_encode_dualsense" => {
            let input: GamepadInputState =
                serde_json::from_value(params.get("state").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let seq = params.get("sequence").and_then(|v| v.as_u64()).unwrap_or(1) as u16;
            Ok(json!({ "bytes": encode_dualsense_input(input, seq) }))
        }
        "ps_connect_probe" => {
            let address = params
                .get("address")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing address".to_string())?;
            let port = params.get("port").and_then(|v| v.as_u64()).unwrap_or(9302) as u16;
            let res = ps_probe_console(address, port)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!(res))
        }
        "save_game_profile" => {
            let key = params
                .get("key")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing key".to_string())?
                .to_string();
            let profile: GameProfileOverride =
                serde_json::from_value(params.get("profile").cloned().unwrap_or(Value::Null))
                    .map_err(|e| e.to_string())?;
            let mut state = store.load_state();
            state.game_profiles.insert(key, profile);
            store.save_state(&state).map_err(|e| e.to_string())?;
            Ok(json!({ "saved": true, "gameProfiles": state.game_profiles }))
        }
        "delete_game_profile" => {
            let key = params
                .get("key")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing key".to_string())?;
            let mut state = store.load_state();
            state.game_profiles.remove(key);
            store.save_state(&state).map_err(|e| e.to_string())?;
            Ok(json!({ "deleted": true, "gameProfiles": state.game_profiles }))
        }
        "export_sync_bundle" => {
            let state = store.load_state();
            let bundle = PrismSyncBundle::from_state(&state);
            let raw = serde_json::to_string_pretty(&bundle).map_err(|e| e.to_string())?;
            Ok(json!({ "bundleJson": raw, "bundle": bundle }))
        }
        "import_sync_bundle" => {
            let raw = params
                .get("bundleJson")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing bundleJson".to_string())?;
            let bundle: PrismSyncBundle = serde_json::from_str(raw).map_err(|e| e.to_string())?;
            let mut state = store.load_state();
            let merged_count = bundle.merge_into(&mut state);
            store.save_state(&state).map_err(|e| e.to_string())?;
            Ok(json!({ "mergedCount": merged_count, "state": state }))
        }
        "send_wol" => {
            let mac = params
                .get("mac")
                .and_then(|v| v.as_str())
                .ok_or_else(|| "Missing mac".to_string())?;
            let broadcast = params
                .get("broadcastIp")
                .and_then(|v| v.as_str())
                .unwrap_or("255.255.255.255");
            let port = params.get("port").and_then(|v| v.as_u64()).unwrap_or(9) as u16;
            send_wol(mac, broadcast, port)
                .await
                .map_err(|e| e.to_string())?;
            Ok(json!({ "sent": true }))
        }
        "submit_feedback" => {
            let sub: FeedbackSubmission =
                serde_json::from_value(params).map_err(|e| e.to_string())?;
            let res = submit_feedback(client, None, &sub).await?;
            Ok(json!(res))
        }
        other => Err(format!("Unknown RPC method: {other}")),
    }
}

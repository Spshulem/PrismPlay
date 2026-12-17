import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Gamepad2, Maximize2, Mic, Send, ShieldAlert, Sliders, X } from 'lucide-react';
import { triggerDualRumble } from '../hooks/useGamepadNav';
import { DirectWebCodecsSession } from '../streaming/directWebCodecs';
import { GfnWebRTCSession, type LiveStreamMetrics } from '../streaming/gfnWebRTC';
import {
  extractGamepadInput,
  GFN_GAMEPAD_BUTTON_MAP,
  type BinaryGamepadInput
} from '../streaming/inputCodecs';
import { XboxWebRTCSession } from '../streaming/xboxWebRTC';
import type {
  CatalogItem,
  GamepadStatus,
  ManualHostEntry,
  StreamQualityConfig
} from '../types';
import { classifyNetworkHealth, domCodeToHidUsage } from '../utils/stateSync';

interface Props {
  item: CatalogItem | null;
  selfTestMode: boolean;
  quality: StreamQualityConfig;
  hosts?: ManualHostEntry[];
  gamepad: GamepadStatus;
  onCycleScaling: () => void;
  onApplySafeProfile?: () => void;
  onClose: () => void;
}

export const StreamSessionView: React.FC<Props> = ({
  item,
  selfTestMode,
  quality,
  hosts = [],
  gamepad,
  onCycleScaling,
  onApplySafeProfile,
  onClose
}) => {
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const gfnRef = useRef<GfnWebRTCSession | null>(null);
  const lastChordToggleRef = useRef(0);
  const [measuredFps, setMeasuredFps] = useState(0);
  const [hasLiveVideo, setHasLiveVideo] = useState(false);
  const [hasDirectCanvasVideo, setHasDirectCanvasVideo] = useState(false);
  const [pointerLocked, setPointerLocked] = useState(false);
  const [showHud, setShowHud] = useState(true);
  const [showQuickMenu, setShowQuickMenu] = useState(false);
  const [showDictationBar, setShowDictationBar] = useState(false);
  const [isListening, setIsListening] = useState(false);
  const [dictationText, setDictationText] = useState('');
  const [chatPrefix, setChatPrefix] = useState<'/p ' | '/g ' | '/s ' | ''>('');
  const [mmoChatMode, setMmoChatMode] = useState(true);
  const [metrics, setMetrics] = useState<LiveStreamMetrics | null>(null);
  const [sessionInfo, setSessionInfo] = useState<string>(
    selfTestMode
      ? 'Offline 5K / 120Hz HDR & Controller Video Lab'
      : 'Initializing live CloudMatch / WebRTC pipeline...'
  );

  useEffect(() => {
    void window.prism?.setWakeLock(true);
    return () => {
      void window.prism?.setWakeLock(false);
    };
  }, []);

  useEffect(() => {
    const onLockChange = () => {
      setPointerLocked(document.pointerLockElement !== null);
    };
    document.addEventListener('pointerlockchange', onLockChange);
    return () => document.removeEventListener('pointerlockchange', onLockChange);
  }, []);

  useEffect(() => {
    if (selfTestMode || !item) return;

    let gfnSession: GfnWebRTCSession | null = null;
    let xboxSession: XboxWebRTCSession | null = null;
    let directSession: DirectWebCodecsSession | null = null;

    if (item.providerId === 'geforceNow') {
      const appId = item.metadata.launchAppId ?? item.id;
      gfnSession = new GfnWebRTCSession(quality, {
        onStatus: (text) => setSessionInfo(text),
        onStream: (stream) => {
          setHasLiveVideo(true);
          if (videoRef.current) {
            videoRef.current.srcObject = stream;
            void videoRef.current.play();
          }
        },
        onMetrics: (m) => setMetrics(m),
        onError: (msg) => setSessionInfo(msg)
      });
      gfnRef.current = gfnSession;
      void gfnSession.start(appId).catch((err: Error) => {
        setSessionInfo(
          `${err.message}. Tip: Sign in natively or launch via Web Portal.`
        );
      });
    } else if (item.providerId === 'xboxCloud' || item.providerId === 'xboxRemote') {
      xboxSession = new XboxWebRTCSession();
      void xboxSession
        .start(
          {
            isRemote: item.providerId === 'xboxRemote',
            titleId: item.metadata.titleId ?? item.id,
            consoleId: item.metadata.consoleId ?? item.id
          },
          {
            onStatus: (text) => setSessionInfo(text),
            onStream: (stream) => {
              setHasLiveVideo(true);
              if (videoRef.current) {
                videoRef.current.srcObject = stream;
                void videoRef.current.play();
              }
            },
            onMetrics: (m) => setMetrics(m),
            onError: (msg) => setSessionInfo(msg)
          }
        )
        .catch((err: Error) => setSessionInfo(err.message));
    } else if (item.providerId === 'moonlight') {
      const host =
        hosts.find((h) => h.providerId === 'moonlight' && h.address === item.metadata.address) ??
        hosts.find((h) => h.providerId === 'moonlight');
      const address = item.metadata.address ?? host?.address;
      const port = Number(item.metadata.port ?? host?.port ?? 47989);
      const appId = item.metadata.appId ?? item.id;
      if (address && window.prism && canvasRef.current) {
        setSessionInfo(`Negotiating Sunshine / Apollo RTSP on ${address}:${port}...`);
        const directCodec = quality.videoCodec === 'h264' ? 'h264' : 'hevc';
        directSession = new DirectWebCodecsSession(canvasRef.current, directCodec, {
          onStatus: (text) => setSessionInfo(text),
          onFirstFrame: () => setHasDirectCanvasVideo(true),
          onMetrics: (m) => setMetrics(m)
        });
        void window.prism
          .rpc<{ wsUrl: string }>('moonlight_start_video_relay', { port: 47998 })
          .then(({ wsUrl }) => directSession?.start(wsUrl))
          .catch(() => {});
        void window.prism
          .rpc<{ rtspUrl: string; rtspHandshakeOk: boolean }>('moonlight_launch_app', {
            address,
            port,
            appId
          })
          .then((res) => {
            setSessionInfo(
              res.rtspHandshakeOk
                ? `Moonlight RTSP READY (${res.rtspUrl}) · WebCodecs + 60Hz input active`
                : `Launched ${item.title} (${res.rtspUrl}) · host did not answer RTSP on 48010`
            );
          })
          .catch((err: Error) => setSessionInfo(err.message));
      } else {
        setSessionInfo(`Connected target ${item.title} (${item.subtitle})`);
      }
    } else if (item.providerId === 'playStationRemote') {
      const host =
        hosts.find(
          (h) => h.providerId === 'playStationRemote' && h.address === item.metadata.address
        ) ?? hosts.find((h) => h.providerId === 'playStationRemote');
      const address = item.metadata.address ?? host?.address;
      const port = Number(item.metadata.port ?? host?.port ?? 9302);
      if (address && window.prism && canvasRef.current) {
        setSessionInfo(`Probing PlayStation Remote Play console ${address}:${port}...`);
        directSession = new DirectWebCodecsSession(canvasRef.current, 'h264', {
          onStatus: (text) => setSessionInfo(text),
          onFirstFrame: () => setHasDirectCanvasVideo(true),
          onMetrics: (m) => setMetrics(m)
        });
        void window.prism
          .rpc<{ wsUrl: string }>('ps_start_video_relay', { port: 9296 })
          .then(({ wsUrl }) => directSession?.start(wsUrl))
          .catch(() => {});
        void window.prism
          .rpc<{ reachable: boolean; latencyMs: number }>('ps_connect_probe', { address, port })
          .then((res) => {
            setSessionInfo(
              res.reachable
                ? `PS Console ${address} reachable (${res.latencyMs}ms) · WebCodecs + DualSense active`
                : `Console ${address}:${port} did not answer UDP SRCH (try Wake-on-LAN first)`
            );
          })
          .catch((err: Error) => setSessionInfo(err.message));
      } else {
        setSessionInfo(`Connected target ${item.title} (${item.subtitle})`);
      }
    } else {
      setSessionInfo(`Connected target ${item.title} (${item.subtitle})`);
    }

    return () => {
      gfnRef.current = null;
      gfnSession?.dispose();
      xboxSession?.dispose();
      directSession?.dispose();
      if (document.pointerLockElement) {
        document.exitPointerLock();
      }
    };
  }, [item, selfTestMode, quality, hosts]);

  useEffect(() => {
    if (hasLiveVideo || hasDirectCanvasVideo) return;
    let rafId = 0;
    let frameCount = 0;
    let windowStart = performance.now();
    let phase = 0;
    let cachedW = 0;
    let cachedH = 0;
    let cachedBgGrad: CanvasGradient | null = null;
    let cachedRampGrad: CanvasGradient | null = null;

    const draw = (now: number) => {
      frameCount++;
      if (now - windowStart >= 500) {
        setMeasuredFps(Math.round((frameCount * 1000) / (now - windowStart)));
        frameCount = 0;
        windowStart = now;
      }

      const canvas = canvasRef.current;
      if (canvas) {
        const ctx = canvas.getContext('2d');
        if (ctx) {
          const w = canvas.width;
          const h = canvas.height;
          phase = (phase + 4) % w;

          if (!cachedBgGrad || !cachedRampGrad || cachedW !== w || cachedH !== h) {
            cachedW = w;
            cachedH = h;
            cachedBgGrad = ctx.createLinearGradient(0, 0, w, h);
            cachedBgGrad.addColorStop(0, '#07111f');
            cachedBgGrad.addColorStop(0.5, '#0f2342');
            cachedBgGrad.addColorStop(1, '#121329');

            cachedRampGrad = ctx.createLinearGradient(w * 0.1, 0, w * 0.9, 0);
            cachedRampGrad.addColorStop(0, '#ef4444');
            cachedRampGrad.addColorStop(0.33, '#22c55e');
            cachedRampGrad.addColorStop(0.66, '#3b82f6');
            cachedRampGrad.addColorStop(1, '#f8fafc');
          }

          ctx.fillStyle = cachedBgGrad;
          ctx.fillRect(0, 0, w, h);

          ctx.fillStyle = 'rgba(56, 189, 248, 0.85)';
          ctx.fillRect(phase, h * 0.25, 14, h * 0.5);

          ctx.fillStyle = cachedRampGrad;
          ctx.fillRect(w * 0.1, h * 0.8, w * 0.8, 18);

          const pads = navigator.getGamepads?.() ?? [];
          let stickX = 0;
          let stickY = 0;
          for (let i = 0; i < pads.length; i++) {
            const p = pads[i];
            if (p && p.connected) {
              stickX = Math.abs(p.axes[0] ?? 0) > 0.08 ? p.axes[0] : 0;
              stickY = Math.abs(p.axes[1] ?? 0) > 0.08 ? p.axes[1] : 0;
              break;
            }
          }
          const cx = w * 0.5 + stickX * 140;
          const cy = h * 0.5 + stickY * 140;
          ctx.strokeStyle = '#34d399';
          ctx.lineWidth = 3;
          ctx.beginPath();
          ctx.arc(cx, cy, 24, 0, Math.PI * 2);
          ctx.stroke();
        }
      }

      rafId = requestAnimationFrame(draw);
    };

    rafId = requestAnimationFrame(draw);
    return () => cancelAnimationFrame(rafId);
  }, [hasLiveVideo, hasDirectCanvasVideo]);

  useEffect(() => {
    const chordMatched =
      (gamepad.activeMask & 0x0310) === 0x0310 || (gamepad.activeMask & 0x0030) === 0x0030;
    if (!chordMatched) return;
    const now = Date.now();
    if (now - lastChordToggleRef.current > 600) {
      lastChordToggleRef.current = now;
      if (document.pointerLockElement) document.exitPointerLock();
      setShowQuickMenu((v) => !v);
    }
  }, [gamepad.activeMask]);

  useEffect(() => {
    if (!item || (item.providerId !== 'moonlight' && item.providerId !== 'playStationRemote')) {
      return;
    }
    if (!gamepad.connected || !window.prism) return;
    const method =
      item.providerId === 'moonlight' ? 'moonlight_encode_gamepad' : 'ps_encode_dualsense';
    let seq = 1;
    let lastState: BinaryGamepadInput | null = null;
    let lastSentMs = 0;
    const id = window.setInterval(() => {
      const pads = navigator.getGamepads?.() ?? [];
      let pad: Gamepad | undefined;
      for (let i = 0; i < pads.length; i++) {
        const candidate = pads[i];
        if (candidate && candidate.connected) {
          pad = candidate;
          break;
        }
      }
      if (!pad) return;
      const state = extractGamepadInput(pad, GFN_GAMEPAD_BUTTON_MAP);
      const now = performance.now();
      const changed =
        !lastState ||
        lastState.buttons !== state.buttons ||
        lastState.leftTrigger !== state.leftTrigger ||
        lastState.rightTrigger !== state.rightTrigger ||
        lastState.leftStickX !== state.leftStickX ||
        lastState.leftStickY !== state.leftStickY ||
        lastState.rightStickX !== state.rightStickX ||
        lastState.rightStickY !== state.rightStickY;
      if (!changed && now - lastSentMs < 100) return;
      lastState = state;
      lastSentMs = now;
      void window.prism?.rpc(method, {
        sequence: seq++,
        state
      });
    }, 16);
    return () => clearInterval(id);
  }, [item, gamepad.connected]);

  useEffect(() => {
    if (selfTestMode || !item) return;
    const onMouseMove = (e: MouseEvent) => {
      if (!document.pointerLockElement) return;
      if (item.providerId === 'geforceNow') {
        gfnRef.current?.sendMouseEvent({ type: 'relativeMove', dx: e.movementX, dy: e.movementY });
      } else if (item.providerId === 'moonlight' && window.prism) {
        void window.prism.rpc('moonlight_encode_mouse', {
          event: { type: 'relativeMove', dx: e.movementX, dy: e.movementY }
        });
      }
    };
    const onMouseButton = (e: MouseEvent, isDown: boolean) => {
      if (!document.pointerLockElement) return;
      const idx = e.button === 0 ? 1 : e.button === 2 ? 3 : 2;
      if (item.providerId === 'geforceNow') {
        gfnRef.current?.sendMouseEvent({ type: 'button', index: idx, isDown });
      } else if (item.providerId === 'moonlight' && window.prism) {
        void window.prism.rpc('moonlight_encode_mouse', {
          event: { type: 'button', index: idx, isDown }
        });
      }
    };
    const onWheel = (e: WheelEvent) => {
      if (!document.pointerLockElement) return;
      const deltaY = Math.round(-e.deltaY);
      if (item.providerId === 'geforceNow') {
        gfnRef.current?.sendMouseEvent({ type: 'wheel', deltaY });
      } else if (item.providerId === 'moonlight' && window.prism) {
        void window.prism.rpc('moonlight_encode_mouse', { event: { type: 'wheel', deltaY } });
      }
    };
    const onMouseDown = (e: MouseEvent) => onMouseButton(e, true);
    const onMouseUp = (e: MouseEvent) => onMouseButton(e, false);

    window.addEventListener('mousemove', onMouseMove);
    window.addEventListener('mousedown', onMouseDown);
    window.addEventListener('mouseup', onMouseUp);
    window.addEventListener('wheel', onWheel);
    return () => {
      window.removeEventListener('mousemove', onMouseMove);
      window.removeEventListener('mousedown', onMouseDown);
      window.removeEventListener('mouseup', onMouseUp);
      window.removeEventListener('wheel', onWheel);
    };
  }, [item, selfTestMode]);

  const sendDictatedText = useCallback(
    async (raw: string) => {
      const cleaned = raw.trim();
      if (!cleaned) return;
      const full = `${chatPrefix}${cleaned}`;
      if (item?.providerId === 'geforceNow' && gfnRef.current) {
        await gfnRef.current.sendTextToChat(full, mmoChatMode, true);
      } else if (window.prism) {
        await window.prism.rpc('gfn_encode_text', {
          text: full,
          pressEnterBefore: mmoChatMode,
          pressEnterAfter: true
        });
      }
      setDictationText('');
    },
    [chatPrefix, mmoChatMode, item?.providerId]
  );

  const toggleVoiceListening = useCallback(() => {
    const win = window as unknown as {
      SpeechRecognition?: new () => {
        continuous: boolean;
        interimResults: boolean;
        lang: string;
        onresult: ((ev: { results: ArrayLike<{ isFinal: boolean; 0: { transcript: string } }> }) => void) | null;
        onerror: (() => void) | null;
        onend: (() => void) | null;
        start: () => void;
        stop: () => void;
      };
      webkitSpeechRecognition?: new () => {
        continuous: boolean;
        interimResults: boolean;
        lang: string;
        onresult: ((ev: { results: ArrayLike<{ isFinal: boolean; 0: { transcript: string } }> }) => void) | null;
        onerror: (() => void) | null;
        onend: (() => void) | null;
        start: () => void;
        stop: () => void;
      };
    };
    const Ctor = win.SpeechRecognition ?? win.webkitSpeechRecognition;
    if (!Ctor) {
      setSessionInfo('SpeechRecognition not exposed here — type in the WoW Chat box and press Enter.');
      return;
    }
    const rec = new Ctor();
    rec.continuous = false;
    rec.interimResults = true;
    rec.lang = 'en-US';
    setIsListening(true);
    rec.onresult = (ev) => {
      let text = '';
      let finalDone = false;
      for (let i = 0; i < ev.results.length; i++) {
        text += ev.results[i][0].transcript;
        if (ev.results[i].isFinal) finalDone = true;
      }
      setDictationText(text);
      if (finalDone) {
        setIsListening(false);
        void sendDictatedText(text);
      }
    };
    rec.onerror = () => setIsListening(false);
    rec.onend = () => setIsListening(false);
    rec.start();
  }, [sendDictatedText]);

  useEffect(() => {
    const handleKey = (e: KeyboardEvent, isDown: boolean) => {
      if (isDown && (e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === 'm') {
        e.preventDefault();
        if (document.pointerLockElement) document.exitPointerLock();
        setShowQuickMenu((v) => !v);
        return;
      }
      if (isDown && ((e.ctrlKey && e.altKey) || e.key === 'Escape')) {
        if (document.pointerLockElement) {
          document.exitPointerLock();
          return;
        } else if (showQuickMenu && e.key === 'Escape') {
          setShowQuickMenu(false);
          return;
        } else if (!showDictationBar && e.key === 'Escape') {
          onClose();
          return;
        }
      }
      if (showDictationBar || selfTestMode || !item) return;
      const hid = domCodeToHidUsage(e.code);
      if (!hid) return;
      const mods = (e.shiftKey ? 1 : 0) | (e.ctrlKey ? 2 : 0) | (e.altKey ? 4 : 0);
      if (item.providerId === 'geforceNow') {
        gfnRef.current?.sendKeyboardEvent(hid, isDown, mods);
      } else if (item.providerId === 'moonlight' && window.prism) {
        void window.prism.rpc('moonlight_encode_keyboard', {
          event: { keyCode: hid, isDown, modifiers: mods }
        });
      }
    };
    const onKeyDown = (e: KeyboardEvent) => handleKey(e, true);
    const onKeyUp = (e: KeyboardEvent) => handleKey(e, false);
    window.addEventListener('keydown', onKeyDown);
    window.addEventListener('keyup', onKeyUp);
    return () => {
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('keyup', onKeyUp);
    };
  }, [onClose, showQuickMenu, showDictationBar, selfTestMode, item]);

  const objectFit =
    quality.scalingMode === 'fit'
      ? 'contain'
      : quality.scalingMode === 'fill'
        ? 'cover'
        : 'fill';

  const hudFps = Math.round(metrics?.fps ?? measuredFps);
  const hudRes = metrics && metrics.width > 0 ? `${metrics.width}×${metrics.height}` : quality.resolution;
  const netHealth = classifyNetworkHealth(metrics?.rttMs ?? 0, metrics?.packetLossPercent ?? 0);

  return (
    <div className="stream-overlay">
      <div className="stream-hud">
        {showHud ? (
          <div
            className="glass-card"
            style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '8px 14px', flexWrap: 'wrap' }}
          >
            <span className="pill green">{hudFps} FPS</span>
            {metrics && (
              <span className={`pill ${netHealth.label === 'Good' ? 'green' : ''}`}>
                Net: {netHealth.label}
              </span>
            )}
            <span style={{ fontSize: 13, fontWeight: 600 }}>
              {selfTestMode ? 'Video Lab Self-Test' : item?.title}
            </span>
            <span style={{ fontSize: 12, color: 'var(--text-muted)' }}>
              {hudRes} · {metrics?.codecName ?? quality.videoCodec} ·{' '}
              {metrics ? `${metrics.bitrateMbps.toFixed(1)} Mbps` : `${quality.bitrateMbps} Mbps`}
              {metrics && metrics.rttMs > 0 ? ` · ${metrics.rttMs.toFixed(0)}ms` : ''}
            </span>
            {netHealth.suggestSafeFallback && quality.resolution !== 'p1080' && onApplySafeProfile && (
              <button
                type="button"
                className="btn"
                style={{ padding: '4px 9px', fontSize: 11.5 }}
                onClick={onApplySafeProfile}
              >
                Switch to 1080p 60Hz SDR
              </button>
            )}
          </div>
        ) : (
          <div />
        )}

        <div style={{ display: 'flex', gap: 8 }}>
          {!selfTestMode && (
            <button
              type="button"
              className={`btn ${showDictationBar ? 'btn-primary' : ''}`}
              data-focusable="true"
              onClick={() => setShowDictationBar((v) => !v)}
              title="Voice Dictation & WoW/MMO Chat"
            >
              <Mic size={14} />
              Dictate Chat
            </button>
          )}
          {hasLiveVideo && (
            <button
              type="button"
              className="btn"
              data-focusable="true"
              onClick={() => {
                if (document.pointerLockElement) document.exitPointerLock();
                else void videoRef.current?.requestPointerLock();
              }}
            >
              {pointerLocked ? 'Release Mouse (Esc)' : 'Capture Mouse'}
            </button>
          )}
          <button
            type="button"
            className="btn"
            data-focusable="true"
            onClick={() => triggerDualRumble()}
          >
            <Gamepad2 size={14} />
            {gamepad.connected ? `${gamepad.name} (Rumble)` : 'No Controller'}
          </button>
          <button type="button" className="btn" data-focusable="true" onClick={onCycleScaling}>
            <Maximize2 size={14} />
            Scale: {quality.scalingMode}
          </button>
          <button
            type="button"
            className="btn"
            data-focusable="true"
            onClick={() => setShowQuickMenu((v) => !v)}
          >
            <Sliders size={14} />
            Quick Menu
          </button>
          <button type="button" className="btn btn-danger" data-focusable="true" onClick={onClose}>
            <X size={14} />
            Disconnect (Esc)
          </button>
        </div>
      </div>

      {showDictationBar && (
        <div
          className="glass-card"
          style={{
            position: 'absolute',
            bottom: 22,
            left: '50%',
            transform: 'translateX(-50%)',
            zIndex: 25,
            width: 'min(720px, 92vw)',
            display: 'flex',
            flexDirection: 'column',
            gap: 8
          }}
        >
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap', alignItems: 'center' }}>
            {(['', '/p ', '/g ', '/s '] as const).map((p) => (
              <button
                key={p || 'direct'}
                type="button"
                className={`btn ${chatPrefix === p ? 'btn-primary' : ''}`}
                style={{ padding: '4px 10px', fontSize: 12 }}
                onClick={() => setChatPrefix(p)}
              >
                {p === '' ? 'Direct' : p.trim()}
              </button>
            ))}
            <label style={{ display: 'flex', alignItems: 'center', gap: 5, fontSize: 12, marginLeft: 'auto' }}>
              <input
                type="checkbox"
                checked={mmoChatMode}
                onChange={(e) => setMmoChatMode(e.target.checked)}
              />
              MMO Chat (Enter → Type → Enter)
            </label>
          </div>
          <div style={{ display: 'flex', gap: 8 }}>
            <button
              type="button"
              className={`btn ${isListening ? 'btn-danger' : 'btn-primary'}`}
              onClick={toggleVoiceListening}
            >
              <Mic size={14} />
              {isListening ? 'Listening...' : 'Speak'}
            </button>
            <input
              className="input-box"
              style={{ flex: 1 }}
              placeholder="Speak or type message for in-game chat..."
              value={dictationText}
              onChange={(e) => setDictationText(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Enter') {
                  e.preventDefault();
                  void sendDictatedText(dictationText);
                }
              }}
            />
            <button
              type="button"
              className="btn btn-primary"
              onClick={() => void sendDictatedText(dictationText)}
            >
              <Send size={14} />
              Send
            </button>
          </div>
        </div>
      )}

      {showQuickMenu && (
        <div
          style={{
            position: 'absolute',
            inset: 0,
            background: 'rgba(2, 6, 23, 0.72)',
            display: 'grid',
            placeItems: 'center',
            zIndex: 30,
            padding: 20
          }}
        >
          <div className="glass-card" style={{ width: '100%', maxWidth: 420, display: 'flex', flexDirection: 'column', gap: 12 }}>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span style={{ fontWeight: 700, fontSize: 16 }}>PrismPlay Quick Menu</span>
              <button type="button" className="btn" onClick={() => setShowQuickMenu(false)}>
                Close
              </button>
            </div>
            <button type="button" className="btn" onClick={() => setShowHud((v) => !v)}>
              {showHud ? 'Hide Telemetry HUD' : 'Show Telemetry HUD'}
            </button>
            <button type="button" className="btn" onClick={() => setShowDictationBar((v) => !v)}>
              {showDictationBar ? 'Hide Voice Dictation Chat' : 'Show Voice Dictation Chat'}
            </button>
            <button type="button" className="btn" onClick={onCycleScaling}>
              Cycle Scaling Mode ({quality.scalingMode})
            </button>
            {pointerLocked && (
              <button
                type="button"
                className="btn"
                onClick={() => {
                  document.exitPointerLock();
                }}
              >
                Release Pointer Lock
              </button>
            )}
            <div style={{ fontSize: 12, color: 'var(--text-muted)', lineHeight: 1.55 }}>
              <strong>Chord Guide:</strong>
              <br />• <strong>L1 + R1 + Start</strong> or <strong>Back + Start</strong> or{' '}
              <strong>Ctrl+Shift+M</strong>: Quick Menu
              <br />• <strong>Ctrl+Alt</strong> or <strong>Esc</strong>: Release Pointer Lock / Disconnect
            </div>
            <button type="button" className="btn btn-danger" onClick={onClose}>
              Disconnect Stream
            </button>
          </div>
        </div>
      )}

      {hasLiveVideo ? (
        <video
          ref={videoRef}
          autoPlay
          playsInline
          onClick={() => {
            if (!document.pointerLockElement) {
              void videoRef.current?.requestPointerLock();
            }
          }}
          style={{ width: '100%', height: '100%', objectFit, background: '#000' }}
        />
      ) : (
        <canvas
          ref={canvasRef}
          width={1920}
          height={1080}
          style={{ width: '100%', height: '100%', objectFit }}
        />
      )}

      {!hasLiveVideo && !hasDirectCanvasVideo && (
        <div
          className="glass-card"
          style={{
            position: 'absolute',
            bottom: showDictationBar ? 120 : 18,
            left: '50%',
            transform: 'translateX(-50%)',
            display: 'flex',
            alignItems: 'center',
            gap: 10,
            fontSize: 12.5
          }}
        >
          <ShieldAlert size={15} color="var(--accent)" />
          <span>{sessionInfo}</span>
        </div>
      )}
    </div>
  );
};

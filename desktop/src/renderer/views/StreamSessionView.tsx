import React, { useEffect, useRef, useState } from 'react';
import { Gamepad2, Maximize2, ShieldAlert, Sliders, X } from 'lucide-react';
import { triggerDualRumble } from '../hooks/useGamepadNav';
import { GfnWebRTCSession, type LiveStreamMetrics } from '../streaming/gfnWebRTC';
import { XboxWebRTCSession } from '../streaming/xboxWebRTC';
import type {
  CatalogItem,
  GamepadStatus,
  ManualHostEntry,
  StreamQualityConfig
} from '../types';

interface Props {
  item: CatalogItem | null;
  selfTestMode: boolean;
  quality: StreamQualityConfig;
  hosts?: ManualHostEntry[];
  gamepad: GamepadStatus;
  onCycleScaling: () => void;
  onClose: () => void;
}

export const StreamSessionView: React.FC<Props> = ({
  item,
  selfTestMode,
  quality,
  hosts = [],
  gamepad,
  onCycleScaling,
  onClose
}) => {
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const lastChordToggleRef = useRef(0);
  const [measuredFps, setMeasuredFps] = useState(0);
  const [hasLiveVideo, setHasLiveVideo] = useState(false);
  const [pointerLocked, setPointerLocked] = useState(false);
  const [showHud, setShowHud] = useState(true);
  const [showQuickMenu, setShowQuickMenu] = useState(false);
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
      if (address && window.prism) {
        setSessionInfo(`Negotiating Sunshine / Apollo RTSP on ${address}:${port}...`);
        void window.prism
          .rpc<{ rtspUrl: string; rtspHandshakeOk: boolean }>('moonlight_launch_app', {
            address,
            port,
            appId
          })
          .then((res) => {
            setSessionInfo(
              res.rtspHandshakeOk
                ? `Moonlight RTSP READY (${res.rtspUrl}) · 60Hz input bridge active`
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
      if (address && window.prism) {
        setSessionInfo(`Probing PlayStation Remote Play console ${address}:${port}...`);
        void window.prism
          .rpc<{ reachable: boolean; latencyMs: number }>('ps_connect_probe', { address, port })
          .then((res) => {
            setSessionInfo(
              res.reachable
                ? `PS Console ${address} reachable (${res.latencyMs}ms) · DualSense HID encoder active`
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
      gfnSession?.dispose();
      xboxSession?.dispose();
      if (document.pointerLockElement) {
        document.exitPointerLock();
      }
    };
  }, [item, selfTestMode, quality]);

  useEffect(() => {
    if (hasLiveVideo) return;
    let rafId = 0;
    let frameCount = 0;
    let windowStart = performance.now();
    let phase = 0;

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

          const grad = ctx.createLinearGradient(0, 0, w, h);
          grad.addColorStop(0, '#07111f');
          grad.addColorStop(0.5, '#0f2342');
          grad.addColorStop(1, '#121329');
          ctx.fillStyle = grad;
          ctx.fillRect(0, 0, w, h);

          ctx.fillStyle = 'rgba(56, 189, 248, 0.85)';
          ctx.fillRect(phase, h * 0.25, 14, h * 0.5);

          const ramp = ctx.createLinearGradient(w * 0.1, 0, w * 0.9, 0);
          ramp.addColorStop(0, '#ef4444');
          ramp.addColorStop(0.33, '#22c55e');
          ramp.addColorStop(0.66, '#3b82f6');
          ramp.addColorStop(1, '#f8fafc');
          ctx.fillStyle = ramp;
          ctx.fillRect(w * 0.1, h * 0.8, w * 0.8, 18);

          const cx = w * 0.5 + gamepad.leftStickX * 140;
          const cy = h * 0.5 + gamepad.leftStickY * 140;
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
  }, [hasLiveVideo, gamepad.leftStickX, gamepad.leftStickY]);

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
    const id = window.setInterval(() => {
      void window.prism?.rpc(method, {
        sequence: seq++,
        state: {
          controllerIndex: 0,
          buttons: gamepad.activeMask,
          leftTrigger: gamepad.leftTrigger,
          rightTrigger: gamepad.rightTrigger,
          leftStickX: gamepad.leftStickX,
          leftStickY: gamepad.leftStickY,
          rightStickX: gamepad.rightStickX,
          rightStickY: gamepad.rightStickY
        }
      });
    }, 16);
    return () => clearInterval(id);
  }, [item, gamepad]);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if ((e.ctrlKey || e.metaKey) && e.shiftKey && e.key.toLowerCase() === 'm') {
        e.preventDefault();
        if (document.pointerLockElement) document.exitPointerLock();
        setShowQuickMenu((v) => !v);
        return;
      }
      if ((e.ctrlKey && e.altKey) || e.key === 'Escape') {
        if (document.pointerLockElement) {
          document.exitPointerLock();
        } else if (showQuickMenu && e.key === 'Escape') {
          setShowQuickMenu(false);
        } else if (e.key === 'Escape') {
          onClose();
        }
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [onClose, showQuickMenu]);

  const objectFit =
    quality.scalingMode === 'fit'
      ? 'contain'
      : quality.scalingMode === 'fill'
        ? 'cover'
        : 'fill';

  const hudFps = Math.round(metrics?.fps ?? measuredFps);
  const hudRes = metrics && metrics.width > 0 ? `${metrics.width}×${metrics.height}` : quality.resolution;

  return (
    <div className="stream-overlay">
      <div className="stream-hud">
        {showHud ? (
          <div
            className="glass-card"
            style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '8px 14px' }}
          >
            <span className="pill green">{hudFps} FPS</span>
            <span style={{ fontSize: 13, fontWeight: 600 }}>
              {selfTestMode ? 'Video Lab Self-Test' : item?.title}
            </span>
            <span style={{ fontSize: 12, color: 'var(--text-muted)' }}>
              {hudRes} · {metrics?.codecName ?? quality.videoCodec} ·{' '}
              {metrics ? `${metrics.bitrateMbps.toFixed(1)} Mbps` : `${quality.bitrateMbps} Mbps`}
              {metrics && metrics.rttMs > 0 ? ` · ${metrics.rttMs.toFixed(0)}ms` : ''}
            </span>
          </div>
        ) : (
          <div />
        )}

        <div style={{ display: 'flex', gap: 8 }}>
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

      {!hasLiveVideo && (
        <div
          className="glass-card"
          style={{
            position: 'absolute',
            bottom: 18,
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

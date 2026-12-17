import React, { useEffect, useRef, useState } from 'react';
import { Gamepad2, Maximize2, ShieldAlert, X } from 'lucide-react';
import type { CatalogItem, GamepadStatus, StreamQualityConfig } from '../types';
import { triggerDualRumble } from '../hooks/useGamepadNav';

interface Props {
  item: CatalogItem | null;
  selfTestMode: boolean;
  quality: StreamQualityConfig;
  gamepad: GamepadStatus;
  onCycleScaling: () => void;
  onClose: () => void;
}

export const StreamSessionView: React.FC<Props> = ({
  item,
  selfTestMode,
  quality,
  gamepad,
  onCycleScaling,
  onClose
}) => {
  const canvasRef = useRef<HTMLCanvasElement | null>(null);
  const [measuredFps, setMeasuredFps] = useState(0);
  const [sessionInfo, setSessionInfo] = useState<string>(
    selfTestMode ? 'Offline 5K / 120Hz HDR & Controller Video Lab' : 'Initializing CloudMatch + WebRTC...'
  );

  useEffect(() => {
    void window.prism?.setWakeLock(true);
    return () => {
      void window.prism?.setWakeLock(false);
    };
  }, []);

  useEffect(() => {
    if (selfTestMode || !item) return;
    if (item.providerId === 'geforceNow') {
      const appId = item.metadata.launchAppId ?? item.id;
      void window.prism
        ?.rpc('gfn_allocate_session', { appId })
        .then((alloc) => {
          setSessionInfo(`CloudMatch Ready: ${JSON.stringify(alloc).slice(0, 96)}`);
        })
        .catch((err: Error) => {
          setSessionInfo(
            `CloudMatch note (${err.message}). Launch directly in Web Portal or sign in natively.`
          );
        });
    } else {
      setSessionInfo(`Connecting to ${item.title} (${quality.videoCodec.toUpperCase()})`);
    }
  }, [item, selfTestMode, quality.videoCodec]);

  useEffect(() => {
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

          // Moving motion-clarity bar for 90Hz/120Hz frame pacing check
          ctx.fillStyle = 'rgba(56, 189, 248, 0.85)';
          ctx.fillRect(phase, h * 0.25, 14, h * 0.5);

          // Wide color / 10-bit gradient ramp
          const ramp = ctx.createLinearGradient(w * 0.1, 0, w * 0.9, 0);
          ramp.addColorStop(0, '#ef4444');
          ramp.addColorStop(0.33, '#22c55e');
          ramp.addColorStop(0.66, '#3b82f6');
          ramp.addColorStop(1, '#f8fafc');
          ctx.fillStyle = ramp;
          ctx.fillRect(w * 0.1, h * 0.8, w * 0.8, 18);

          // Stick telemetry reticle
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
  }, [gamepad.leftStickX, gamepad.leftStickY]);

  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [onClose]);

  const objectFit =
    quality.scalingMode === 'fit'
      ? 'contain'
      : quality.scalingMode === 'fill'
        ? 'cover'
        : 'fill';

  return (
    <div className="stream-overlay">
      <div className="stream-hud">
        <div className="glass-card" style={{ display: 'flex', alignItems: 'center', gap: 10, padding: '8px 14px' }}>
          <span className="pill green">{measuredFps} FPS</span>
          <span style={{ fontSize: 13, fontWeight: 600 }}>
            {selfTestMode ? 'Video Lab Self-Test' : item?.title}
          </span>
          <span style={{ fontSize: 12, color: 'var(--text-muted)' }}>
            {quality.resolution} · {quality.videoCodec} · {quality.bitrateMbps} Mbps
          </span>
        </div>

        <div style={{ display: 'flex', gap: 8 }}>
          <button
            type="button"
            className="btn"
            data-focusable="true"
            onClick={() => triggerDualRumble()}
          >
            <Gamepad2 size={14} />
            {gamepad.connected ? `${gamepad.name} (Test Rumble)` : 'No Controller'}
          </button>
          <button type="button" className="btn" data-focusable="true" onClick={onCycleScaling}>
            <Maximize2 size={14} />
            Scale: {quality.scalingMode}
          </button>
          <button type="button" className="btn btn-danger" data-focusable="true" onClick={onClose}>
            <X size={14} />
            Disconnect (Esc)
          </button>
        </div>
      </div>

      <canvas
        ref={canvasRef}
        width={1920}
        height={1080}
        style={{ width: '100%', height: '100%', objectFit }}
      />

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
    </div>
  );
};

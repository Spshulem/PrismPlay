import React from 'react';
import { Monitor, Sliders } from 'lucide-react';
import type {
  PlatformInfo,
  StreamQualityConfig,
  StreamResolution,
  StreamScalingMode,
  StreamVideoCodec
} from '../types';

interface Props {
  quality: StreamQualityConfig;
  platform: PlatformInfo | null;
  onChange: (next: StreamQualityConfig) => void;
}

const RESOLUTIONS: { value: StreamResolution; label: string }[] = [
  { value: 'auto', label: 'Auto (Match Display)' },
  { value: 'steamDeck800p', label: 'Steam Deck Native (1280×800)' },
  { value: 'p1080', label: '1080p (1920×1080)' },
  { value: 'p1440', label: '1440p (2560×1440)' },
  { value: 'wqxga1610', label: '16:10 QHD+ (2560×1600)' },
  { value: 'uhd4K', label: '4K (3840×2160)' },
  { value: 'uhd5K', label: '5K (5120×2880)' },
  { value: 'uw1080', label: 'Ultrawide 1080p (2560×1080)' },
  { value: 'uw1440', label: 'Ultrawide 1440p (3440×1440)' }
];

export const SettingsView: React.FC<Props> = ({ quality, platform, onChange }) => {
  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16, maxWidth: 780 }}>
      <div className="glass-card" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between' }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
          <Monitor size={18} color="var(--accent)" />
          <div>
            <div style={{ fontWeight: 700 }}>Detected Hardware &amp; Display</div>
            <div style={{ fontSize: 12.5, color: 'var(--text-muted)' }}>
              {platform
                ? `${platform.os} (${platform.arch}) · ${platform.displayWidth}×${platform.displayHeight} · ${
                    platform.isSteamDeck ? 'Steam Deck / Gamescope' : 'Desktop'
                  }`
                : 'Detecting platform...'}
            </div>
          </div>
        </div>
        <button
          type="button"
          className="btn"
          data-focusable="true"
          onClick={() =>
            onChange({
              ...quality,
              resolution: 'steamDeck800p',
              targetFps: 90,
              videoCodec: 'hevcMain10',
              bitrateMbps: 45,
              steamDeckMode: true
            })
          }
        >
          Apply Steam Deck OLED Preset
        </button>
      </div>

      <div className="glass-card" style={{ display: 'flex', flexDirection: 'column', gap: 14 }}>
        <div style={{ display: 'flex', alignItems: 'center', gap: 8, fontWeight: 700 }}>
          <Sliders size={16} color="var(--accent)" />
          Video &amp; Controller Pipeline
        </div>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <span>Stream Resolution</span>
          <select
            className="input-box"
            value={quality.resolution}
            onChange={(e) => onChange({ ...quality, resolution: e.target.value as StreamResolution })}
          >
            {RESOLUTIONS.map((r) => (
              <option key={r.value} value={r.value}>
                {r.label}
              </option>
            ))}
          </select>
        </label>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <span>Target Frame Rate</span>
          <select
            className="input-box"
            value={quality.targetFps}
            onChange={(e) => onChange({ ...quality, targetFps: Number(e.target.value) })}
          >
            <option value={60}>60 Hz</option>
            <option value={90}>90 Hz (Steam Deck OLED)</option>
            <option value={120}>120 Hz</option>
          </select>
        </label>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <span>Video Codec</span>
          <select
            className="input-box"
            value={quality.videoCodec}
            onChange={(e) => onChange({ ...quality, videoCodec: e.target.value as StreamVideoCodec })}
          >
            <option value="auto">Auto (HEVC Main10 → AV1 → H.264)</option>
            <option value="hevcMain10">HEVC Main10 (10-bit HDR)</option>
            <option value="av1">AV1 Hardware Decode</option>
            <option value="h264">H.264 Compatibility</option>
          </select>
        </label>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <span>Scaling Mode</span>
          <select
            className="input-box"
            value={quality.scalingMode}
            onChange={(e) => onChange({ ...quality, scalingMode: e.target.value as StreamScalingMode })}
          >
            <option value="fit">Fit (Original Aspect)</option>
            <option value="fill">Fill (Crop Edges)</option>
            <option value="stretch">Stretch</option>
          </select>
        </label>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 16 }}>
          <span>Max Bitrate ({quality.bitrateMbps} Mbps)</span>
          <input
            type="range"
            min={5}
            max={150}
            value={quality.bitrateMbps}
            onChange={(e) => onChange({ ...quality, bitrateMbps: Number(e.target.value) })}
            style={{ width: 240 }}
          />
        </label>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <span>10-bit HDR Pipeline (VA-API / D3D11)</span>
          <input
            type="checkbox"
            checked={quality.preferHdr10}
            onChange={(e) => onChange({ ...quality, preferHdr10: e.target.checked })}
          />
        </label>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <span>Steam Deck / Big Picture Fullscreen Layout</span>
          <input
            type="checkbox"
            checked={quality.steamDeckMode}
            onChange={(e) => {
              void window.prism?.setFullscreen(e.target.checked);
              onChange({ ...quality, steamDeckMode: e.target.checked });
            }}
          />
        </label>

        <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <span>Dual-Motor Controller Haptics</span>
          <input
            type="checkbox"
            checked={quality.enableHaptics}
            onChange={(e) => onChange({ ...quality, enableHaptics: e.target.checked })}
          />
        </label>
      </div>
    </div>
  );
};

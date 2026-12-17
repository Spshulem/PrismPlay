import { describe, expect, it } from 'vitest';
import type { CatalogItem } from '../types';
import { buildGfnPeerSignInUrl } from '../streaming/gfnWebRTC';
import {
  decodeXboxVibration,
  encodeGfnGamepad,
  encodeGfnKeyboard,
  encodeGfnMouseEvent,
  encodeGfnTextSequence,
  encodeXboxGamepadReport
} from '../streaming/inputCodecs';
import {
  applyGameProfile,
  classifyNetworkHealth,
  defaultQualityForPlatform,
  domCodeToHidUsage,
  mergeRemoteRecents,
  recommendedDimensionsForDisplay,
  splitGfnCatalog
} from '../utils/stateSync';

describe('PrismPlay Desktop stateSync & Steam Deck presets', () => {
  it('builds valid GFN WebSocket peer sign_in URLs', () => {
    const ws = buildGfnPeerSignInUrl('wss://rig.nvidiagrid.net/nvst/', 'sess-42', 'peer-123');
    expect(ws).toBe(
      'wss://rig.nvidiagrid.net/nvst/sign_in?peer_id=peer-123&version=2&peer_role=1&pairing_id=sess-42'
    );
  });

  it('selects native 1280x800 90Hz Steam Deck preset', () => {
    const preset = defaultQualityForPlatform(true, 1280, 800);
    expect(preset.resolution).toBe('steamDeck800p');
    expect(preset.targetFps).toBe(90);
    expect(preset.steamDeckMode).toBe(true);
    expect(recommendedDimensionsForDisplay(1280, 800)).toEqual([1280, 800]);
    expect(recommendedDimensionsForDisplay(3840, 2160)).toEqual([3840, 2160]);
  });

  it('hydrates remote GFN recently played titles newest-first without clobbering local recents', () => {
    const localLaunch: CatalogItem = {
      id: 'local-1',
      providerId: 'geforceNow',
      title: 'Hades II',
      subtitle: 'Launched from Web Portal',
      artworkUrl: null,
      storefront: null,
      isConsoleTarget: false,
      supportsHdr: true,
      supports120hz: true,
      metadata: { launchAppId: 'local-1' }
    };
    const catalog: CatalogItem[] = [
      {
        id: 'local-1',
        providerId: 'geforceNow',
        title: 'Hades II',
        subtitle: 'STEAM',
        artworkUrl: 'https://img.nvidiagrid.net/hades2.jpg;f=webp;w=360',
        storefront: 'STEAM',
        isConsoleTarget: false,
        supportsHdr: true,
        supports120hz: true,
        metadata: { launchAppId: 'local-1', gfnInLibrary: 'true' }
      },
      {
        id: 'older-game',
        providerId: 'geforceNow',
        title: 'Portal 2',
        subtitle: 'STEAM',
        isConsoleTarget: false,
        supportsHdr: true,
        supports120hz: true,
        metadata: { gfnLastPlayedDate: '2026-12-01T10:00:00Z', gfnInLibrary: 'true' }
      },
      {
        id: 'newer-game',
        providerId: 'geforceNow',
        title: 'Cyberpunk 2077',
        subtitle: 'STEAM',
        isConsoleTarget: false,
        supportsHdr: true,
        supports120hz: true,
        metadata: { gfnLastPlayedDate: '2026-12-12T20:00:00Z', gfnInLibrary: 'true' }
      }
    ];

    const merged = mergeRemoteRecents([localLaunch], 'geforceNow', catalog);
    expect(merged.map((i) => i.id)).toEqual(['local-1', 'newer-game', 'older-game']);
    expect(merged[0].artworkUrl).toBe('https://img.nvidiagrid.net/hades2.jpg;f=webp;w=360');
    expect(merged[0].subtitle).toBe('STEAM');

    const split = splitGfnCatalog(catalog);
    expect(split.recentlyPlayed.map((i) => i.id)).toEqual(['newer-game', 'older-game']);
    expect(split.library.map((i) => i.id)).toEqual(['local-1']);
  });

  it('applies per-game profile overrides and clamps bitrate safely', () => {
    const base = defaultQualityForPlatform(false, 3840, 2160);
    const updated = applyGameProfile(base, {
      resolution: 'p1440',
      targetFps: 90,
      bitrateMbps: 500,
      preferHdr10: false
    });
    expect(updated.resolution).toBe('p1440');
    expect(updated.targetFps).toBe(90);
    expect(updated.bitrateMbps).toBe(150);
    expect(updated.preferHdr10).toBe(false);
    expect(applyGameProfile(base, null)).toEqual(base);
  });

  it('classifies adaptive network health and maps DOM keycodes to USB HID usages', () => {
    expect(classifyNetworkHealth(18, 0.0).label).toBe('Good');
    expect(classifyNetworkHealth(60, 0.8).label).toBe('Fair');
    expect(classifyNetworkHealth(110, 2.0)).toEqual({ label: 'Poor', suggestSafeFallback: true });
    expect(domCodeToHidUsage('KeyW')).toBe(0x1a);
    expect(domCodeToHidUsage('Enter')).toBe(0x28);
    expect(domCodeToHidUsage('Slash')).toBe(0x38);
  });

  it('encodes zero-IPC GFN and Xbox binary input matching Rust wire formats', () => {
    const state = {
      controllerIndex: 0,
      buttons: 0x1000,
      leftTrigger: 1.0,
      rightTrigger: 0.5,
      leftStickX: 0.5,
      leftStickY: -0.5,
      rightStickX: 0.0,
      rightStickY: 1.0
    };
    const v2 = encodeGfnGamepad(state, 1, 2, 123_456);
    expect(v2.length).toBe(38);
    expect(new DataView(v2.buffer).getUint32(0, true)).toBe(12);
    expect(v2[14]).toBe(255);
    expect(v2[26]).toBe(0x55);

    const v3 = encodeGfnGamepad(state, 42, 3, 987_654);
    expect(v3.length).toBe(54);
    expect(v3[0]).toBe(0x23);
    expect(v3[9]).toBe(0x26);
    expect(v3[13]).toBe(0x21);
    expect(new DataView(v3.buffer).getUint16(14, false)).toBe(38);

    const mv = encodeGfnMouseEvent({ type: 'relativeMove', dx: 12, dy: -6 }, 3, 1_000);
    expect(mv.length).toBe(34);
    expect(mv[0]).toBe(0x23);

    const kb = encodeGfnKeyboard(0x28, true, 0, 2, 2_000);
    expect(kb.length).toBe(18);
    expect(new DataView(kb.buffer).getUint16(4, false)).toBe(0x0d);
    expect(new DataView(kb.buffer).getUint16(8, false)).toBe(0x1c);

    const pkts = encodeGfnTextSequence('/p hi', true, true, 3, 10_000);
    expect(pkts.length).toBe(14);

    const xbox = encodeXboxGamepadReport({ ...state, buttons: 0x1010 }, 7, 1234.5);
    expect(xbox.length).toBe(38);
    expect(new DataView(xbox.buffer).getUint16(16, true)).toBe(0x0014);

    const vib = decodeXboxVibration(new Uint8Array([128, 0, 1, 0, 80, 40, 20, 10, 250, 0]));
    expect(vib).not.toBeNull();
    expect(vib!.leftMotor).toBeCloseTo(0.8, 2);
    expect(vib!.durationSeconds).toBeCloseTo(0.25, 2);
  });
});

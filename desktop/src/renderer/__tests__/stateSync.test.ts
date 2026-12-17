import { describe, expect, it } from 'vitest';
import type { CatalogItem } from '../types';
import { buildGfnPeerSignInUrl } from '../streaming/gfnWebRTC';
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
});

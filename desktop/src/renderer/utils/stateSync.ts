import type {
  CatalogItem,
  GameProfileOverride,
  ProviderId,
  StreamQualityConfig
} from '../types';

export const MAX_RECENT_ITEMS = 12;

export function applyGameProfile(
  base: StreamQualityConfig,
  override?: GameProfileOverride | null
): StreamQualityConfig {
  if (!override) return base;
  return {
    ...base,
    resolution: override.resolution ?? base.resolution,
    targetFps: override.targetFps ?? base.targetFps,
    bitrateMbps:
      override.bitrateMbps != null
        ? Math.max(5, Math.min(150, override.bitrateMbps))
        : base.bitrateMbps,
    preferHdr10: override.preferHdr10 ?? base.preferHdr10
  };
}

export function recommendedDimensionsForDisplay(
  width: number,
  height: number
): [number, number] {
  if (width <= 0 || height <= 0) return [1920, 1080];
  const longSide = Math.max(width, height);
  const shortSide = Math.min(width, height);
  if (longSide >= 3200 && shortSide >= 1800) return [3840, 2160];
  if (longSide >= 2400 && shortSide >= 1350) return [2560, 1440];
  if (longSide === 1280 && shortSide === 800) return [1280, 800];
  return [1920, 1080];
}

export function defaultQualityForPlatform(isSteamDeck: boolean, width: number, height: number): StreamQualityConfig {
  if (isSteamDeck) {
    return {
      resolution: 'steamDeck800p',
      targetFps: 90,
      videoCodec: 'hevcMain10',
      preferHdr10: true,
      bitrateMbps: 45,
      scalingMode: 'fit',
      enableHaptics: true,
      steamDeckMode: true,
      displayNativeWidth: width || 1280,
      displayNativeHeight: height || 800
    };
  }
  return {
    resolution: 'auto',
    targetFps: 120,
    videoCodec: 'auto',
    preferHdr10: true,
    bitrateMbps: 75,
    scalingMode: 'fit',
    enableHaptics: true,
    steamDeckMode: false,
    displayNativeWidth: width,
    displayNativeHeight: height
  };
}

export function mergeRemoteRecents(
  existingRecents: CatalogItem[],
  providerId: ProviderId,
  catalogItems: CatalogItem[]
): CatalogItem[] {
  const updated = existingRecents.map((existing) => {
    if (existing.providerId !== providerId) return existing;
    const match = catalogItems.find(
      (c) =>
        c.id === existing.id ||
        c.metadata.launchAppId === existing.id ||
        existing.metadata.launchAppId === c.id
    );
    if (!match) return existing;
    return {
      ...existing,
      artworkUrl: existing.artworkUrl ?? match.artworkUrl ?? null,
      storefront: existing.storefront ?? match.storefront ?? null,
      subtitle:
        existing.subtitle === 'Launched from Web Portal' ? match.subtitle : existing.subtitle,
      metadata: { ...match.metadata, ...existing.metadata }
    };
  });

  const remotePlayed = catalogItems
    .filter((item) => Boolean(item.metadata.gfnLastPlayedDate))
    .sort((a, b) =>
      (b.metadata.gfnLastPlayedDate ?? '').localeCompare(a.metadata.gfnLastPlayedDate ?? '')
    );

  for (const candidate of remotePlayed) {
    if (updated.length >= MAX_RECENT_ITEMS) break;
    const present = updated.some(
      (existing) =>
        existing.providerId === providerId &&
        (existing.id === candidate.id ||
          existing.id === candidate.metadata.launchAppId ||
          existing.metadata.launchAppId === candidate.id)
    );
    if (!present) {
      updated.push(candidate);
    }
  }

  return updated.slice(0, MAX_RECENT_ITEMS);
}

export function splitGfnCatalog(items: CatalogItem[]): {
  recentlyPlayed: CatalogItem[];
  library: CatalogItem[];
  browse: CatalogItem[];
} {
  const recentlyPlayed = items
    .filter((i) => Boolean(i.metadata.gfnLastPlayedDate))
    .sort((a, b) =>
      (b.metadata.gfnLastPlayedDate ?? '').localeCompare(a.metadata.gfnLastPlayedDate ?? '')
    );
  const library = items.filter(
    (i) => !i.metadata.gfnLastPlayedDate && i.metadata.gfnInLibrary === 'true'
  );
  const browse = items.filter(
    (i) => !i.metadata.gfnLastPlayedDate && i.metadata.gfnInLibrary !== 'true'
  );
  return { recentlyPlayed, library, browse };
}

export function classifyNetworkHealth(
  rttMs: number,
  packetLossPercent: number
): { label: 'Good' | 'Fair' | 'Poor'; suggestSafeFallback: boolean } {
  if (packetLossPercent > 1.5 || rttMs > 85) {
    return { label: 'Poor', suggestSafeFallback: true };
  }
  if (packetLossPercent > 0.4 || rttMs > 45) {
    return { label: 'Fair', suggestSafeFallback: false };
  }
  return { label: 'Good', suggestSafeFallback: false };
}

export function domCodeToHidUsage(code: string): number | null {
  if (code.startsWith('Key') && code.length === 4) {
    const ch = code.charCodeAt(3);
    if (ch >= 65 && ch <= 90) return 0x04 + (ch - 65);
  }
  if (code.startsWith('Digit') && code.length === 6) {
    const d = code.charCodeAt(5);
    if (d === 48) return 0x27;
    if (d >= 49 && d <= 57) return 0x1e + (d - 49);
  }
  const map: Record<string, number> = {
    Enter: 0x28,
    Escape: 0x29,
    Backspace: 0x2a,
    Tab: 0x2b,
    Space: 0x2c,
    Minus: 0x2d,
    Equal: 0x2e,
    BracketLeft: 0x2f,
    BracketRight: 0x30,
    Backslash: 0x31,
    Semicolon: 0x33,
    Quote: 0x34,
    Backquote: 0x35,
    Comma: 0x36,
    Period: 0x37,
    Slash: 0x38,
    ArrowRight: 0x4f,
    ArrowLeft: 0x50,
    ArrowDown: 0x51,
    ArrowUp: 0x52,
    ControlLeft: 0xe0,
    ShiftLeft: 0xe1,
    AltLeft: 0xe2,
    MetaLeft: 0xe3,
    ControlRight: 0xe4,
    ShiftRight: 0xe5,
    AltRight: 0xe6,
    MetaRight: 0xe7
  };
  return map[code] ?? null;
}

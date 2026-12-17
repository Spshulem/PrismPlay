export type ProviderId =
  | 'geforceNow'
  | 'xboxCloud'
  | 'xboxRemote'
  | 'playStationRemote'
  | 'playStationCloud'
  | 'boosteroid'
  | 'amazonLuna'
  | 'moonlight';

export interface ProviderDescriptor {
  id: ProviderId;
  displayName: string;
  shortTag: string;
  subtitle: string;
  iconName: string;
  accentHex: string;
  maturity: 'ready' | 'roadmapStub';
  supportsWebOAuth: boolean;
  supportsDeviceCodeAuth: boolean;
  supportsCatalog: boolean;
  supportsConsoleTargets: boolean;
  supportsHdr10Bit: boolean;
  supports120Hz: boolean;
  maxResolutionLabel: string;
  portalUrl?: string | null;
  disclaimer: string;
}

export interface CatalogItem {
  id: string;
  providerId: ProviderId;
  title: string;
  subtitle: string;
  artworkUrl?: string | null;
  storefront?: string | null;
  isConsoleTarget: boolean;
  supportsHdr: boolean;
  supports120hz: boolean;
  metadata: Record<string, string>;
}

export type StreamResolution =
  | 'auto'
  | 'steamDeck800p'
  | 'p1080'
  | 'p1440'
  | 'uhd4K'
  | 'uhd5K'
  | 'uw1080'
  | 'uw1440'
  | 'wqxga1610';

export type StreamVideoCodec = 'auto' | 'hevcMain10' | 'av1' | 'h264';
export type StreamScalingMode = 'fit' | 'fill' | 'stretch';

export interface StreamQualityConfig {
  resolution: StreamResolution;
  targetFps: number;
  videoCodec: StreamVideoCodec;
  preferHdr10: boolean;
  bitrateMbps: number;
  scalingMode: StreamScalingMode;
  enableHaptics: boolean;
  steamDeckMode: boolean;
  displayNativeWidth: number;
  displayNativeHeight: number;
}

export interface ManualHostEntry {
  id: string;
  providerId: ProviderId;
  displayName: string;
  address: string;
  port: number;
  macAddress?: string | null;
  isPaired: boolean;
}

export interface GameProfileOverride {
  resolution?: StreamResolution | null;
  targetFps?: number | null;
  bitrateMbps?: number | null;
  preferHdr10?: boolean | null;
  deadzone?: number | null;
  gyroToMouse?: boolean | null;
}

export interface PersistedAppState {
  quality: StreamQualityConfig;
  favorites: CatalogItem[];
  recents: CatalogItem[];
  hosts: ManualHostEntry[];
  gameProfiles?: Record<string, GameProfileOverride>;
}

export interface UpdateCheckResult {
  currentVersion: string;
  latestVersion: string;
  hasUpdate: boolean;
  releaseUrl: string;
  publishedAt?: string | null;
}

export interface PlatformInfo {
  os: string;
  arch: string;
  isSteamDeck: boolean;
  displayWidth: number;
  displayHeight: number;
  scaleFactor: number;
}

export interface GamepadStatus {
  connected: boolean;
  name: string;
  activeMask: number;
  leftStickX: number;
  leftStickY: number;
  rightStickX: number;
  rightStickY: number;
  leftTrigger: number;
  rightTrigger: number;
}

declare global {
  interface Window {
    prism?: {
      rpc: <T = unknown>(
        method: string,
        params?: Record<string, unknown> | unknown[]
      ) => Promise<T>;
      platformInfo: () => Promise<PlatformInfo>;
      openExternal: (url: string) => Promise<boolean>;
      setFullscreen: (enabled: boolean) => Promise<boolean>;
      setWakeLock: (active: boolean) => Promise<boolean>;
      clearPartition: (partition: string) => Promise<boolean>;
      checkForUpdates: () => Promise<UpdateCheckResult>;
    };
  }
}

import React, { useCallback, useEffect, useMemo, useState } from 'react';
import {
  Gamepad2,
  Home,
  Info,
  MessageSquarePlus,
  Settings,
  Tv
} from 'lucide-react';
import { useGamepadNav } from './hooks/useGamepadNav';
import type {
  CatalogItem,
  GameProfileOverride,
  ManualHostEntry,
  PersistedAppState,
  PlatformInfo,
  ProviderDescriptor,
  ProviderId,
  StreamQualityConfig
} from './types';
import {
  applyGameProfile,
  defaultQualityForPlatform,
  mergeRemoteRecents
} from './utils/stateSync';
import { AboutView } from './views/AboutView';
import { FeedbackModal } from './views/FeedbackModal';
import { HomeHubView } from './views/HomeHubView';
import { ProviderDetailView } from './views/ProviderDetailView';
import { SettingsView } from './views/SettingsView';
import { StreamSessionView } from './views/StreamSessionView';

type ActiveSection =
  | { kind: 'home' }
  | { kind: 'settings' }
  | { kind: 'about' }
  | { kind: 'provider'; providerId: ProviderId };

export const App: React.FC = () => {
  const [platform, setPlatform] = useState<PlatformInfo | null>(null);
  const [providers, setProviders] = useState<ProviderDescriptor[]>([]);
  const [state, setState] = useState<PersistedAppState>({
    quality: defaultQualityForPlatform(false, 1920, 1080),
    favorites: [],
    recents: [],
    hosts: [],
    gameProfiles: {}
  });
  const [gfnSignedIn, setGfnSignedIn] = useState(false);
  const [xboxSignedIn, setXboxSignedIn] = useState(false);
  const [catalogs, setCatalogs] = useState<Partial<Record<ProviderId, CatalogItem[]>>>({});
  const [searchQueries, setSearchQueries] = useState<Partial<Record<ProviderId, string>>>({});
  const [loadingProvider, setLoadingProvider] = useState<ProviderId | null>(null);
  const [section, setSection] = useState<ActiveSection>({ kind: 'home' });
  const [activeStreamItem, setActiveStreamItem] = useState<CatalogItem | null>(null);
  const [selfTestActive, setSelfTestActive] = useState(false);
  const [showFeedback, setShowFeedback] = useState(false);
  const [notice, setNotice] = useState<string | null>(null);
  const [xboxPrompt, setXboxPrompt] = useState<{
    userCode: string;
    verificationUri: string;
    deviceCode: string;
  } | null>(null);

  const refreshGfnCatalog = useCallback(async (query?: string) => {
    if (!window.prism) return;
    setLoadingProvider('geforceNow');
    try {
      const items = await window.prism.rpc<CatalogItem[]>('gfn_fetch_catalog', {
        query: query ?? ''
      });
      setCatalogs((prev) => ({ ...prev, geforceNow: items }));
      if (!query?.trim()) {
        setState((prev) => {
          const mergedRecents = mergeRemoteRecents(prev.recents, 'geforceNow', items);
          if (mergedRecents === prev.recents) return prev;
          void window.prism?.rpc('save_recents', mergedRecents);
          return { ...prev, recents: mergedRecents };
        });
      }
    } catch (err) {
      setNotice(err instanceof Error ? err.message : 'Failed to sync GeForce NOW library');
    } finally {
      setLoadingProvider(null);
    }
  }, []);

  const refreshXbox = useCallback(async (providerId: 'xboxCloud' | 'xboxRemote', query?: string) => {
    if (!window.prism) return;
    setLoadingProvider(providerId);
    try {
      const method = providerId === 'xboxRemote' ? 'xbox_fetch_consoles' : 'xbox_fetch_catalog';
      const items = await window.prism.rpc<CatalogItem[]>(method, { query: query ?? '' });
      setCatalogs((prev) => ({ ...prev, [providerId]: items }));
    } catch (err) {
      setNotice(err instanceof Error ? err.message : 'Failed to sync Xbox library');
    } finally {
      setLoadingProvider(null);
    }
  }, []);

  const runLanDiscovery = useCallback(
    async (providerId: ProviderId) => {
      if (!window.prism) return;
      setLoadingProvider(providerId);
      try {
        if (providerId === 'playStationRemote') {
          const consoles = await window.prism.rpc<
            { hostId: string; name: string; model: string; address: string; port: number }[]
          >('discover_ps_consoles', { timeoutMs: 1400 });
          if (consoles.length === 0) {
            setNotice('No PS5 / PS4 consoles responded to UDP broadcast. You can add an IP manually.');
          } else {
            setState((prev) => {
              const merged = [...prev.hosts];
              for (const c of consoles) {
                if (!merged.some((h) => h.address === c.address && h.providerId === 'playStationRemote')) {
                  merged.unshift({
                    id: c.hostId,
                    providerId: 'playStationRemote',
                    displayName: `${c.name} (${c.model})`,
                    address: c.address,
                    port: c.port,
                    isPaired: true
                  });
                }
              }
              void window.prism?.rpc('save_hosts', merged);
              return { ...prev, hosts: merged };
            });
            setNotice(`Found ${consoles.length} PlayStation console(s) on your LAN.`);
          }
        } else if (providerId === 'moonlight') {
          const hosts = state.hosts.filter((h) => h.providerId === 'moonlight');
          if (hosts.length === 0) {
            setNotice('Add a Sunshine / Apollo host IP first, then click Sync Host Apps.');
            return;
          }
          const allApps: CatalogItem[] = [];
          for (const h of hosts) {
            const res = await window.prism.rpc<{
              info: { hostname: string; macAddress?: string | null; isPaired: boolean };
              apps: CatalogItem[];
            }>('moonlight_query_host', { address: h.address, port: h.port });
            allApps.push(...res.apps);
          }
          setCatalogs((prev) => ({ ...prev, moonlight: allApps }));
          setNotice(`Synced ${allApps.length} Sunshine/Apollo app(s) across ${hosts.length} host(s).`);
        }
      } catch (err) {
        setNotice(err instanceof Error ? err.message : 'LAN discovery failed');
      } finally {
        setLoadingProvider(null);
      }
    },
    [state.hosts]
  );

  useEffect(() => {
    let mounted = true;
    const bootstrap = async () => {
      if (!window.prism) return;
      const [plat, provs] = await Promise.all([
        window.prism.platformInfo(),
        window.prism.rpc<ProviderDescriptor[]>('list_providers')
      ]);
      if (!mounted) return;
      setPlatform(plat);
      setProviders(provs);

      const loaded = await window.prism.rpc<{
        state: PersistedAppState;
        gfnSignedIn: boolean;
        xboxSignedIn: boolean;
      }>('load_state', {
        displayWidth: plat.displayWidth,
        displayHeight: plat.displayHeight
      });
      if (!mounted) return;
      setState(loaded.state);
      setGfnSignedIn(loaded.gfnSignedIn);
      setXboxSignedIn(loaded.xboxSignedIn);
      if (loaded.gfnSignedIn) {
        void refreshGfnCatalog('');
      }
      if (loaded.xboxSignedIn) {
        void refreshXbox('xboxCloud', '');
        void refreshXbox('xboxRemote', '');
      }
    };
    void bootstrap();
    return () => {
      mounted = false;
    };
  }, [refreshGfnCatalog, refreshXbox]);

  const sectionsCycle = useMemo<ActiveSection[]>(() => {
    return [
      { kind: 'home' },
      ...providers.map((p): ActiveSection => ({ kind: 'provider', providerId: p.id })),
      { kind: 'settings' },
      { kind: 'about' }
    ];
  }, [providers]);

  const cycleSection = useCallback(
    (delta: number) => {
      const idx = sectionsCycle.findIndex((s) => JSON.stringify(s) === JSON.stringify(section));
      if (idx < 0 || sectionsCycle.length === 0) return;
      const next = (idx + delta + sectionsCycle.length) % sectionsCycle.length;
      setSection(sectionsCycle[next]);
    },
    [section, sectionsCycle]
  );

  const gamepad = useGamepadNav({
    disabled: Boolean(activeStreamItem || selfTestActive),
    onBack: () => {
      if (showFeedback) setShowFeedback(false);
      else if (section.kind !== 'home') setSection({ kind: 'home' });
    },
    onNextSection: () => cycleSection(1),
    onPrevSection: () => cycleSection(-1),
    onMenu: () => setSection({ kind: 'settings' })
  });

  const updateQuality = (next: StreamQualityConfig) => {
    setState((prev) => ({ ...prev, quality: next }));
    void window.prism?.rpc('save_quality', next as unknown as Record<string, unknown>);
  };

  const saveGameProfile = async (key: string, profile: GameProfileOverride) => {
    const res = await window.prism?.rpc<{ gameProfiles: Record<string, GameProfileOverride> }>(
      'save_game_profile',
      { key, profile: profile as unknown as Record<string, unknown> }
    );
    setState((prev) => ({
      ...prev,
      gameProfiles: res?.gameProfiles ?? { ...(prev.gameProfiles ?? {}), [key]: profile }
    }));
  };

  const deleteGameProfile = async (key: string) => {
    const res = await window.prism?.rpc<{ gameProfiles: Record<string, GameProfileOverride> }>(
      'delete_game_profile',
      { key }
    );
    setState((prev) => {
      const next = { ...(prev.gameProfiles ?? {}) };
      delete next[key];
      return { ...prev, gameProfiles: res?.gameProfiles ?? next };
    });
  };

  const exportSyncBundle = async (): Promise<string> => {
    if (!window.prism) {
      return JSON.stringify(
        {
          version: 1,
          exportedAt: new Date().toISOString(),
          quality: state.quality,
          favorites: state.favorites,
          hosts: state.hosts,
          gameProfiles: state.gameProfiles ?? {}
        },
        null,
        2
      );
    }
    const res = await window.prism.rpc<{ bundleJson: string }>('export_sync_bundle');
    return res.bundleJson;
  };

  const importSyncBundle = async (bundleJson: string): Promise<void> => {
    if (!window.prism) return;
    const res = await window.prism.rpc<{ mergedCount: number; state: PersistedAppState }>(
      'import_sync_bundle',
      { bundleJson }
    );
    setState(res.state);
    setNotice(`Imported backup bundle (${res.mergedCount} new favorite/host entries merged).`);
  };

  const activeEffectiveQuality = useMemo(() => {
    if (!activeStreamItem) return state.quality;
    const key = `${activeStreamItem.providerId}:${activeStreamItem.id}`;
    return applyGameProfile(state.quality, state.gameProfiles?.[key]);
  }, [activeStreamItem, state.quality, state.gameProfiles]);

  const toggleFavorite = (item: CatalogItem) => {
    setState((prev) => {
      const exists = prev.favorites.some(
        (f) => f.providerId === item.providerId && f.id === item.id
      );
      const nextFavs = exists
        ? prev.favorites.filter((f) => !(f.providerId === item.providerId && f.id === item.id))
        : [item, ...prev.favorites];
      void window.prism?.rpc('save_favorites', nextFavs);
      return { ...prev, favorites: nextFavs };
    });
  };

  const launchItem = (item: CatalogItem) => {
    setState((prev) => {
      const nextRecents = [
        item,
        ...prev.recents.filter((r) => !(r.providerId === item.providerId && r.id === item.id))
      ].slice(0, 12);
      void window.prism?.rpc('save_recents', nextRecents);
      return { ...prev, recents: nextRecents };
    });
    setSelfTestActive(false);
    setActiveStreamItem(item);
  };

  const startGfnOAuth = async () => {
    if (!window.prism) return;
    try {
      const prep = await window.prism.rpc<{ authorizeUrl: string }>('gfn_start_oauth', {
        awaitCallback: false,
        steamDeck: platform?.isSteamDeck ?? false
      });
      await window.prism.openExternal(prep.authorizeUrl);
      const res = await window.prism.rpc<{ signedIn: boolean }>('gfn_start_oauth', {
        awaitCallback: true,
        steamDeck: platform?.isSteamDeck ?? false
      });
      if (res.signedIn) {
        setGfnSignedIn(true);
        await refreshGfnCatalog('');
      }
    } catch (err) {
      setNotice(err instanceof Error ? err.message : 'Sign-in failed');
    }
  };

  const startXboxDeviceCode = async () => {
    if (!window.prism) return;
    try {
      const prompt = await window.prism.rpc<{
        userCode: string;
        verificationUri: string;
        deviceCode: string;
        interval?: number;
      }>('xbox_start_device_code');
      setXboxPrompt(prompt);
      await window.prism.openExternal(prompt.verificationUri);

      const pollLoop = async () => {
        for (let attempt = 0; attempt < 60; attempt++) {
          await new Promise((r) => setTimeout(r, (prompt.interval ?? 5) * 1000));
          try {
            await window.prism!.rpc('xbox_poll_device_code', { deviceCode: prompt.deviceCode });
            setXboxSignedIn(true);
            setXboxPrompt(null);
            await Promise.all([refreshXbox('xboxCloud', ''), refreshXbox('xboxRemote', '')]);
            return;
          } catch (err) {
            const msg = err instanceof Error ? err.message : '';
            if (!msg.includes('pending')) {
              setNotice(msg);
              return;
            }
          }
        }
      };
      void pollLoop();
    } catch (err) {
      setNotice(err instanceof Error ? err.message : 'Device code error');
    }
  };

  const activeProvider =
    section.kind === 'provider'
      ? providers.find((p) => p.id === section.providerId) ?? null
      : null;

  return (
    <div className={`app-shell ${state.quality.steamDeckMode ? 'deck-mode' : ''}`}>
      <aside className="sidebar">
        <div className="brand-header">
          <div className="brand-badge">P</div>
          <div>
            <div style={{ fontWeight: 800, fontSize: 15 }}>PrismPlay</div>
            <div style={{ fontSize: 11, color: 'var(--text-muted)' }}>
              {platform?.isSteamDeck ? 'Steam Deck Mode' : 'Desktop Native'}
            </div>
          </div>
        </div>

        <div>
          <div className="nav-group-label">Overview</div>
          <button
            type="button"
            className={`nav-item ${section.kind === 'home' ? 'active' : ''}`}
            data-focusable="true"
            onClick={() => setSection({ kind: 'home' })}
          >
            <Home size={16} /> Home Hub
          </button>
          <button
            type="button"
            className="nav-item"
            data-focusable="true"
            onClick={() => setSelfTestActive(true)}
          >
            <Tv size={16} /> 5K / 120Hz Video Lab
          </button>
        </div>

        <div style={{ flex: 1 }}>
          <div className="nav-group-label">Streaming Services</div>
          {providers.map((p) => {
            const active = section.kind === 'provider' && section.providerId === p.id;
            return (
              <button
                key={p.id}
                type="button"
                className={`nav-item ${active ? 'active' : ''}`}
                data-focusable="true"
                onClick={() => setSection({ kind: 'provider', providerId: p.id })}
              >
                <span
                  style={{
                    width: 8,
                    height: 8,
                    borderRadius: '50%',
                    background: p.accentHex,
                    flexShrink: 0
                  }}
                />
                <span style={{ flex: 1, overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>
                  {p.displayName}
                </span>
              </button>
            );
          })}
        </div>

        <div>
          <div className="nav-group-label">App</div>
          <button
            type="button"
            className={`nav-item ${section.kind === 'settings' ? 'active' : ''}`}
            data-focusable="true"
            onClick={() => setSection({ kind: 'settings' })}
          >
            <Settings size={16} /> Quality &amp; Steam Deck
          </button>
          <button
            type="button"
            className={`nav-item`}
            data-focusable="true"
            onClick={() => setShowFeedback(true)}
          >
            <MessageSquarePlus size={16} /> Send Feedback
          </button>
          <button
            type="button"
            className={`nav-item ${section.kind === 'about' ? 'active' : ''}`}
            data-focusable="true"
            onClick={() => setSection({ kind: 'about' })}
          >
            <Info size={16} /> About &amp; Tip
          </button>
        </div>
      </aside>

      <main className="main-pane">
        <header className="top-bar">
          <div style={{ fontWeight: 700, fontSize: 16 }}>
            {section.kind === 'home' && 'Home Hub'}
            {section.kind === 'settings' && 'Video Quality & Steam Deck Settings'}
            {section.kind === 'about' && 'About PrismPlay'}
            {activeProvider && activeProvider.displayName}
          </div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 10 }}>
            <span className={`pill ${gamepad.connected ? 'green' : ''}`}>
              <Gamepad2 size={13} />
              {gamepad.connected ? gamepad.name : 'Controller Ready'}
            </span>
          </div>
        </header>

        {notice && (
          <div
            style={{
              margin: '12px 24px 0',
              padding: '10px 14px',
              borderRadius: 10,
              background: 'rgba(251, 191, 36, 0.14)',
              border: '1px solid rgba(251, 191, 36, 0.35)',
              display: 'flex',
              justifyContent: 'space-between',
              alignItems: 'center',
              fontSize: 13
            }}
          >
            <span>{notice}</span>
            <button type="button" className="btn" onClick={() => setNotice(null)}>
              Dismiss
            </button>
          </div>
        )}

        {xboxPrompt && (
          <div
            style={{
              margin: '12px 24px 0',
              padding: '10px 14px',
              borderRadius: 10,
              background: 'rgba(16, 124, 16, 0.2)',
              border: '1px solid rgba(52, 211, 153, 0.35)',
              display: 'flex',
              justifyContent: 'space-between',
              alignItems: 'center',
              fontSize: 13
            }}
          >
            <span>
              Enter code <strong>{xboxPrompt.userCode}</strong> at {xboxPrompt.verificationUri}
            </span>
            <button type="button" className="btn" onClick={() => setXboxPrompt(null)}>
              Done
            </button>
          </div>
        )}

        <div className="scroll-content">
          {section.kind === 'home' && (
            <HomeHubView
              providers={providers}
              recents={state.recents}
              favorites={state.favorites}
              hosts={state.hosts}
              gfnSignedIn={gfnSignedIn}
              onSelectProvider={(id) => setSection({ kind: 'provider', providerId: id })}
              onLaunchItem={launchItem}
              onClearRecents={() => {
                setState((prev) => ({ ...prev, recents: [] }));
                void window.prism?.rpc('save_recents', []);
              }}
              onOpenSelfTest={() => setSelfTestActive(true)}
            />
          )}

          {section.kind === 'settings' && (
            <SettingsView
              quality={state.quality}
              platform={platform}
              onChange={updateQuality}
              onExportSyncBundle={exportSyncBundle}
              onImportSyncBundle={importSyncBundle}
            />
          )}

          {section.kind === 'about' && <AboutView />}

          {activeProvider && (
            <ProviderDetailView
              provider={activeProvider}
              catalog={catalogs[activeProvider.id] ?? []}
              favorites={state.favorites}
              hosts={state.hosts}
              isSignedIn={
                (activeProvider.id === 'geforceNow' && gfnSignedIn) ||
                ((activeProvider.id === 'xboxCloud' || activeProvider.id === 'xboxRemote') &&
                  xboxSignedIn)
              }
              isLoading={loadingProvider === activeProvider.id}
              searchQuery={searchQueries[activeProvider.id] ?? ''}
              onSearchChange={(q) => {
                setSearchQueries((prev) => ({ ...prev, [activeProvider.id]: q }));
                if (activeProvider.id === 'geforceNow' && gfnSignedIn) {
                  void refreshGfnCatalog(q);
                } else if (activeProvider.id === 'xboxCloud' && xboxSignedIn) {
                  void refreshXbox('xboxCloud', q);
                }
              }}
              onRefresh={() => {
                if (activeProvider.id === 'geforceNow') {
                  void refreshGfnCatalog(searchQueries.geforceNow);
                } else if (activeProvider.id === 'xboxCloud' || activeProvider.id === 'xboxRemote') {
                  void refreshXbox(activeProvider.id, searchQueries[activeProvider.id]);
                } else if (
                  activeProvider.id === 'playStationRemote' ||
                  activeProvider.id === 'moonlight'
                ) {
                  void runLanDiscovery(activeProvider.id);
                }
              }}
              onSignInOAuth={startGfnOAuth}
              onDeviceCodeSignIn={startXboxDeviceCode}
              onSignOut={async () => {
                if (activeProvider.id === 'geforceNow') {
                  await window.prism?.rpc('gfn_sign_out');
                  setGfnSignedIn(false);
                  setCatalogs((prev) => ({ ...prev, geforceNow: [] }));
                } else if (
                  activeProvider.id === 'xboxCloud' ||
                  activeProvider.id === 'xboxRemote'
                ) {
                  await window.prism?.rpc('xbox_sign_out');
                  setXboxSignedIn(false);
                  setCatalogs((prev) => ({ ...prev, xboxCloud: [], xboxRemote: [] }));
                }
              }}
              onLaunchItem={launchItem}
              onToggleFavorite={toggleFavorite}
              onAddHost={(host) => {
                const entry: ManualHostEntry = {
                  ...host,
                  id: `host-${Date.now()}`,
                  isPaired: true
                };
                setState((prev) => {
                  const hosts = [entry, ...prev.hosts];
                  void window.prism?.rpc('save_hosts', hosts);
                  return { ...prev, hosts };
                });
              }}
              onDiscoverLan={
                activeProvider.supportsConsoleTargets
                  ? () => {
                      void runLanDiscovery(activeProvider.id);
                    }
                  : undefined
              }
              onWakeHost={async (mac) => {
                try {
                  await window.prism?.rpc('send_wol', { mac });
                  setNotice(`Wake-on-LAN magic packet sent to ${mac}`);
                } catch (err) {
                  setNotice(err instanceof Error ? err.message : 'Wake-on-LAN failed');
                }
              }}
              onAdoptGfnToken={async (jwt) => {
                const res = await window.prism?.rpc<{ signedIn: boolean }>('gfn_adopt_token', {
                  jwt
                });
                if (res?.signedIn) {
                  setGfnSignedIn(true);
                  await refreshGfnCatalog('');
                  setNotice('Synced portal login into Native GeForce NOW library.');
                }
              }}
              gameProfiles={state.gameProfiles}
              onSaveGameProfile={(key, profile) => {
                void saveGameProfile(key, profile);
              }}
              onDeleteGameProfile={(key) => {
                void deleteGameProfile(key);
              }}
            />
          )}
        </div>
      </main>

      {(activeStreamItem || selfTestActive) && (
        <StreamSessionView
          item={activeStreamItem}
          selfTestMode={selfTestActive}
          quality={activeEffectiveQuality}
          hosts={state.hosts}
          gamepad={gamepad}
          onCycleScaling={() => {
            const order: StreamQualityConfig['scalingMode'][] = ['fit', 'fill', 'stretch'];
            const next =
              order[(order.indexOf(state.quality.scalingMode) + 1) % order.length];
            updateQuality({ ...state.quality, scalingMode: next });
          }}
          onApplySafeProfile={() => {
            updateQuality({
              ...state.quality,
              resolution: 'p1080',
              targetFps: 60,
              videoCodec: 'h264',
              preferHdr10: false,
              bitrateMbps: 25
            });
          }}
          onClose={() => {
            setActiveStreamItem(null);
            setSelfTestActive(false);
          }}
        />
      )}

      {showFeedback && (
        <FeedbackModal
          platform={platform}
          quality={state.quality}
          initialService={activeProvider?.displayName}
          onClose={() => setShowFeedback(false)}
        />
      )}
    </div>
  );
};

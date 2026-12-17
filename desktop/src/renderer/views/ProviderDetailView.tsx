import React, { useMemo, useRef, useState } from 'react';
import {
  Globe,
  HardDrive,
  LogIn,
  LogOut,
  Play,
  Power,
  RefreshCw,
  Search,
  Sliders,
  Star
} from 'lucide-react';
import type {
  CatalogItem,
  GameProfileOverride,
  ManualHostEntry,
  ProviderDescriptor,
  StreamResolution
} from '../types';
import { splitGfnCatalog } from '../utils/stateSync';

interface Props {
  provider: ProviderDescriptor;
  catalog: CatalogItem[];
  favorites: CatalogItem[];
  hosts: ManualHostEntry[];
  isSignedIn: boolean;
  isLoading: boolean;
  searchQuery: string;
  onSearchChange: (q: string) => void;
  onRefresh: () => void;
  onSignInOAuth: () => void;
  onDeviceCodeSignIn: () => void;
  onSignOut: () => void;
  onLaunchItem: (item: CatalogItem) => void;
  onToggleFavorite: (item: CatalogItem) => void;
  onAddHost: (host: Omit<ManualHostEntry, 'id' | 'isPaired'>) => void;
  onWakeHost: (mac: string) => void;
  onDiscoverLan?: () => void;
  onAdoptGfnToken: (jwt: string) => void;
  gameProfiles?: Record<string, GameProfileOverride>;
  onSaveGameProfile?: (key: string, profile: GameProfileOverride) => void;
  onDeleteGameProfile?: (key: string) => void;
}

export const ProviderDetailView: React.FC<Props> = ({
  provider,
  catalog,
  favorites,
  hosts,
  isSignedIn,
  isLoading,
  searchQuery,
  onSearchChange,
  onRefresh,
  onSignInOAuth,
  onDeviceCodeSignIn,
  onSignOut,
  onLaunchItem,
  onToggleFavorite,
  onAddHost,
  onWakeHost,
  onDiscoverLan,
  onAdoptGfnToken,
  gameProfiles,
  onSaveGameProfile,
  onDeleteGameProfile
}) => {
  const defaultMode = provider.supportsCatalog ? 'library' : 'portal';
  const [mode, setMode] = useState<'library' | 'portal' | 'favorites'>(defaultMode);
  const [showHostForm, setShowHostForm] = useState(false);
  const [editingProfileItem, setEditingProfileItem] = useState<CatalogItem | null>(null);
  const [profileRes, setProfileRes] = useState<string>('');
  const [profileFps, setProfileFps] = useState<string>('');
  const [profileBitrate, setProfileBitrate] = useState<string>('');
  const [profileHdr, setProfileHdr] = useState<'inherit' | 'on' | 'off'>('inherit');
  const [hostName, setHostName] = useState('');
  const [hostAddr, setHostAddr] = useState('');
  const [hostPort, setHostPort] = useState('47989');
  const [hostMac, setHostMac] = useState('');
  const [portalFullscreen, setPortalFullscreen] = useState(false);
  const webviewRef = useRef<HTMLElement | null>(null);

  const providerFavs = favorites.filter((f) => f.providerId === provider.id);
  const providerHosts = hosts.filter((h) => h.providerId === provider.id);
  const isFav = (item: CatalogItem) =>
    favorites.some((f) => f.providerId === item.providerId && f.id === item.id);

  const gfnSplit = useMemo(() => {
    if (provider.id !== 'geforceNow' || searchQuery.trim().length > 0) return null;
    const split = splitGfnCatalog(catalog);
    if (split.recentlyPlayed.length === 0 && split.library.length === 0) return null;
    return split;
  }, [provider.id, catalog, searchQuery]);

  const renderCards = (items: CatalogItem[]) => (
    <div className="grid-cards">
      {items.map((item) => {
        const starred = isFav(item);
        const badge = item.metadata.gfnLastPlayedDate
          ? { text: 'Played', cls: 'pill' }
          : item.metadata.gfnInLibrary === 'true'
            ? { text: 'In Library', cls: 'pill green' }
            : null;
        return (
          <div key={item.id} className="glass-card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
            <div style={{ position: 'relative' }}>
              {item.artworkUrl ? (
                <img src={item.artworkUrl} alt={item.title} className="game-thumb" />
              ) : (
                <div
                  className="game-thumb"
                  style={{ height: 74, display: 'grid', placeItems: 'center', color: 'var(--text-muted)' }}
                >
                  {provider.shortTag}
                </div>
              )}
              <button
                type="button"
                className="btn"
                data-focusable="true"
                onClick={() => {
                  const existing = gameProfiles?.[`${item.providerId}:${item.id}`];
                  setProfileRes(existing?.resolution ?? '');
                  setProfileFps(existing?.targetFps ? String(existing.targetFps) : '');
                  setProfileBitrate(existing?.bitrateMbps ? String(existing.bitrateMbps) : '');
                  setProfileHdr(
                    existing?.preferHdr10 == null ? 'inherit' : existing.preferHdr10 ? 'on' : 'off'
                  );
                  setEditingProfileItem(item);
                }}
                style={{
                  position: 'absolute',
                  top: 6,
                  left: 6,
                  padding: '5px 7px',
                  borderRadius: 999,
                  background: gameProfiles?.[`${item.providerId}:${item.id}`]
                    ? 'rgba(56,189,248,0.85)'
                    : 'rgba(8,12,18,0.75)'
                }}
                title="Per-Game Stream Profile"
              >
                <Sliders size={14} color="#f8fafc" />
              </button>
              <button
                type="button"
                className="btn"
                data-focusable="true"
                onClick={() => onToggleFavorite(item)}
                style={{
                  position: 'absolute',
                  top: 6,
                  right: 6,
                  padding: '5px 7px',
                  borderRadius: 999,
                  background: 'rgba(8,12,18,0.75)'
                }}
                title={starred ? 'Remove Favorite' : 'Save Favorite'}
              >
                <Star size={14} color={starred ? '#fbbf24' : '#cbd5e1'} fill={starred ? '#fbbf24' : 'none'} />
              </button>
            </div>
            <div style={{ fontWeight: 700, fontSize: 14, whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis' }}>
              {item.title}
            </div>
            <div style={{ display: 'flex', alignItems: 'center', gap: 6, fontSize: 12, color: 'var(--text-muted)' }}>
              <span style={{ overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' }}>{item.subtitle}</span>
              {badge && <span className={badge.cls}>{badge.text}</span>}
            </div>
            <button
              type="button"
              className="btn btn-primary"
              data-focusable="true"
              onClick={() => onLaunchItem(item)}
            >
              <Play size={14} />
              {item.isConsoleTarget ? 'Connect' : 'Stream'}
            </button>
          </div>
        );
      })}
    </div>
  );

  return (
    <>
      <div className="glass-card" style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
        <div>
          <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
            <h2 style={{ margin: 0, fontSize: 20 }}>{provider.displayName}</h2>
            <span className="pill">{provider.maxResolutionLabel}</span>
          </div>
          <div style={{ fontSize: 12.5, color: 'var(--text-muted)', marginTop: 4 }}>
            {provider.subtitle}
          </div>
        </div>

        <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {provider.supportsCatalog && (
            <button
              type="button"
              className={`btn ${mode === 'library' ? 'btn-primary' : ''}`}
              data-focusable="true"
              onClick={() => setMode('library')}
            >
              Native Library
            </button>
          )}
          {provider.portalUrl && (
            <button
              type="button"
              className={`btn ${mode === 'portal' ? 'btn-primary' : ''}`}
              data-focusable="true"
              onClick={() => setMode('portal')}
            >
              <Globe size={14} />
              Web Portal
            </button>
          )}
          <button
            type="button"
            className={`btn ${mode === 'favorites' ? 'btn-primary' : ''}`}
            data-focusable="true"
            onClick={() => setMode('favorites')}
          >
            <Star size={14} />
            Favorites ({providerFavs.length})
          </button>

          {provider.supportsConsoleTargets && (
            <>
              <button
                type="button"
                className="btn"
                data-focusable="true"
                onClick={() => setShowHostForm((v) => !v)}
              >
                <HardDrive size={14} />
                Add Host / IP
              </button>
              {onDiscoverLan && (
                <button
                  type="button"
                  className="btn"
                  data-focusable="true"
                  onClick={onDiscoverLan}
                  disabled={isLoading}
                >
                  <RefreshCw size={14} />
                  {provider.id === 'moonlight' ? 'Sync Host Apps' : 'Discover LAN'}
                </button>
              )}
            </>
          )}

          {provider.supportsWebOAuth && !isSignedIn && (
            <button type="button" className="btn btn-primary" data-focusable="true" onClick={onSignInOAuth}>
              <LogIn size={14} />
              Sign In
            </button>
          )}
          {provider.supportsDeviceCodeAuth && !isSignedIn && (
            <button type="button" className="btn btn-primary" data-focusable="true" onClick={onDeviceCodeSignIn}>
              <LogIn size={14} />
              Code / QR Sign-In
            </button>
          )}
          {isSignedIn && (
            <button type="button" className="btn" data-focusable="true" onClick={onSignOut}>
              <LogOut size={14} />
              Sign Out
            </button>
          )}
        </div>
      </div>

      {showHostForm && (
        <div className="glass-card" style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(160px, 1fr))', gap: 10 }}>
          <input className="input-box" placeholder="Display Name (e.g. Gaming PC)" value={hostName} onChange={(e) => setHostName(e.target.value)} />
          <input className="input-box" placeholder="Host IP / Hostname" value={hostAddr} onChange={(e) => setHostAddr(e.target.value)} />
          <input className="input-box" placeholder="Port" value={hostPort} onChange={(e) => setHostPort(e.target.value)} />
          <input className="input-box" placeholder="MAC for Wake-on-LAN (opt)" value={hostMac} onChange={(e) => setHostMac(e.target.value)} />
          <button
            type="button"
            className="btn btn-primary"
            data-focusable="true"
            onClick={() => {
              if (!hostAddr.trim()) return;
              onAddHost({
                providerId: provider.id,
                displayName: hostName.trim() || hostAddr.trim(),
                address: hostAddr.trim(),
                port: Number(hostPort) || 47989,
                macAddress: hostMac.trim() || null
              });
              setHostName('');
              setHostAddr('');
              setHostMac('');
              setShowHostForm(false);
            }}
          >
            Save Host
          </button>
        </div>
      )}

      {provider.supportsConsoleTargets && providerHosts.length > 0 && mode !== 'portal' && (
        <div style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
          <h3 style={{ margin: 0 }}>Configured Hosts &amp; Consoles</h3>
          <div className="grid-cards">
            {providerHosts.map((h) => (
              <div key={h.id} className="glass-card" style={{ display: 'flex', flexDirection: 'column', gap: 8 }}>
                <div style={{ fontWeight: 700 }}>{h.displayName}</div>
                <div style={{ fontSize: 12, color: 'var(--text-muted)' }}>
                  {h.address}:{h.port}
                </div>
                <div style={{ display: 'flex', gap: 8 }}>
                  <button
                    type="button"
                    className="btn btn-primary"
                    data-focusable="true"
                    style={{ flex: 1 }}
                    onClick={() =>
                      onLaunchItem({
                        id: h.id,
                        providerId: provider.id,
                        title: h.displayName,
                        subtitle: `${h.address}:${h.port}`,
                        isConsoleTarget: true,
                        supportsHdr: provider.supportsHdr10Bit,
                        supports120hz: provider.supports120Hz,
                        metadata: { address: h.address, port: String(h.port) }
                      })
                    }
                  >
                    <Play size={14} /> Connect
                  </button>
                  {h.macAddress && (
                    <button
                      type="button"
                      className="btn"
                      data-focusable="true"
                      onClick={() => onWakeHost(h.macAddress!)}
                      title="Send Wake-on-LAN Magic Packet"
                    >
                      <Power size={14} /> Wake
                    </button>
                  )}
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {mode === 'library' && (
        <>
          <div style={{ display: 'flex', gap: 10, alignItems: 'center' }}>
            <div style={{ position: 'relative', flex: 1 }}>
              <Search size={15} color="var(--text-muted)" style={{ position: 'absolute', left: 11, top: 10 }} />
              <input
                className="input-box"
                style={{ width: '100%', paddingLeft: 34 }}
                placeholder={`Search ${provider.displayName} titles...`}
                value={searchQuery}
                onChange={(e) => onSearchChange(e.target.value)}
              />
            </div>
            <button
              type="button"
              className="btn"
              data-focusable="true"
              onClick={onRefresh}
              disabled={isLoading}
            >
              <RefreshCw size={14} />
              {isLoading ? 'Syncing...' : 'Refresh'}
            </button>
          </div>

          {gfnSplit ? (
            <div style={{ display: 'flex', flexDirection: 'column', gap: 20 }}>
              {gfnSplit.recentlyPlayed.length > 0 && (
                <section>
                  <h3 style={{ margin: '0 0 10px' }}>Recently Played on GeForce NOW</h3>
                  {renderCards(gfnSplit.recentlyPlayed)}
                </section>
              )}
              {gfnSplit.library.length > 0 && (
                <section>
                  <h3 style={{ margin: '0 0 10px' }}>Your GeForce NOW Library</h3>
                  {renderCards(gfnSplit.library)}
                </section>
              )}
              {gfnSplit.browse.length > 0 && (
                <section>
                  <h3 style={{ margin: '0 0 10px' }}>Browse Catalog</h3>
                  {renderCards(gfnSplit.browse)}
                </section>
              )}
            </div>
          ) : catalog.length > 0 ? (
            renderCards(catalog)
          ) : (
            <div className="glass-card" style={{ textAlign: 'center', padding: 36, color: 'var(--text-muted)' }}>
              {isSignedIn
                ? 'No matching titles found. Try another search or switch to Web Portal.'
                : 'Sign in above or switch to Web Portal to browse and stream with persistent cookies.'}
            </div>
          )}
        </>
      )}

      {mode === 'favorites' &&
        (providerFavs.length > 0 ? (
          renderCards(providerFavs)
        ) : (
          <div className="glass-card" style={{ textAlign: 'center', padding: 36, color: 'var(--text-muted)' }}>
            Star any title to pin it here and on the Home Hub.
          </div>
        ))}

      {mode === 'portal' && provider.portalUrl && (
        <div
          className={portalFullscreen ? 'stream-overlay' : 'glass-card'}
          style={{
            display: 'flex',
            flexDirection: 'column',
            gap: 8,
            padding: portalFullscreen ? 0 : 10,
            minHeight: 540,
            flex: 1
          }}
        >
          <div style={{ display: 'flex', gap: 8, padding: portalFullscreen ? '8px 12px' : 0, alignItems: 'center' }}>
            <span style={{ fontSize: 12.5, color: 'var(--text-muted)' }}>
              Persistent Web Portal ({provider.shortTag}) — logins stay saved across launches
            </span>
            <div style={{ flex: 1 }} />
            {provider.id === 'geforceNow' && (
              <button
                type="button"
                className="btn"
                data-focusable="true"
                onClick={async () => {
                  const el = webviewRef.current as unknown as {
                    executeJavaScript?: (script: string) => Promise<string | null>;
                  } | null;
                  if (!el?.executeJavaScript) return;
                  const token = await el.executeJavaScript(
                    `(() => {
                      for (let i = 0; i < localStorage.length; i++) {
                        const k = localStorage.key(i);
                        const v = localStorage.getItem(k) || '';
                        if (v.startsWith('eyJ') && v.split('.').length === 3) return v;
                      }
                      return null;
                    })()`
                  );
                  if (token) onAdoptGfnToken(token);
                }}
              >
                Sync Login to Native Library
              </button>
            )}
            <button
              type="button"
              className="btn"
              data-focusable="true"
              onClick={() => {
                const el = webviewRef.current as unknown as { reload?: () => void } | null;
                el?.reload?.();
              }}
            >
              Reload
            </button>
            <button
              type="button"
              className="btn btn-primary"
              data-focusable="true"
              onClick={() => setPortalFullscreen((v) => !v)}
            >
              {portalFullscreen ? 'Exit Fullscreen' : 'Fullscreen Portal'}
            </button>
          </div>
          {React.createElement('webview', {
            ref: webviewRef,
            src: provider.portalUrl,
            partition: `persist:${provider.id}`,
            allowpopups: 'true',
            style: {
              width: '100%',
              flex: 1,
              minHeight: 490,
              borderRadius: portalFullscreen ? 0 : 10,
              background: '#000'
            }
          })}
        </div>
      )}
      {editingProfileItem && (
        <div
          style={{
            position: 'fixed',
            inset: 0,
            background: 'rgba(2, 6, 23, 0.72)',
            display: 'grid',
            placeItems: 'center',
            zIndex: 40,
            padding: 20
          }}
        >
          <div className="glass-card" style={{ width: '100%', maxWidth: 440, display: 'flex', flexDirection: 'column', gap: 12 }}>
            <div style={{ fontWeight: 700, fontSize: 16 }}>
              Per-Game Profile: {editingProfileItem.title}
            </div>
            <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span>Resolution</span>
              <select className="input-box" value={profileRes} onChange={(e) => setProfileRes(e.target.value)}>
                <option value="">Use Global Default</option>
                <option value="steamDeck800p">Steam Deck (1280×800)</option>
                <option value="p1080">1080p</option>
                <option value="p1440">1440p</option>
                <option value="uhd4K">4K</option>
                <option value="uhd5K">5K</option>
              </select>
            </label>
            <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span>Frame Rate</span>
              <select className="input-box" value={profileFps} onChange={(e) => setProfileFps(e.target.value)}>
                <option value="">Use Global Default</option>
                <option value="60">60 Hz</option>
                <option value="90">90 Hz</option>
                <option value="120">120 Hz</option>
              </select>
            </label>
            <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span>Max Bitrate (Mbps)</span>
              <input
                className="input-box"
                type="number"
                min={5}
                max={150}
                placeholder="Global Default"
                value={profileBitrate}
                onChange={(e) => setProfileBitrate(e.target.value)}
                style={{ width: 150 }}
              />
            </label>
            <label style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
              <span>10-bit HDR10</span>
              <select
                className="input-box"
                value={profileHdr}
                onChange={(e) => setProfileHdr(e.target.value as 'inherit' | 'on' | 'off')}
              >
                <option value="inherit">Use Global Default</option>
                <option value="on">Force On (HDR10)</option>
                <option value="off">Force Off (SDR)</option>
              </select>
            </label>
            <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, marginTop: 6 }}>
              <button
                type="button"
                className="btn"
                onClick={() => {
                  onDeleteGameProfile?.(`${editingProfileItem.providerId}:${editingProfileItem.id}`);
                  setEditingProfileItem(null);
                }}
              >
                Reset
              </button>
              <div style={{ display: 'flex', gap: 8 }}>
                <button type="button" className="btn" onClick={() => setEditingProfileItem(null)}>
                  Cancel
                </button>
                <button
                  type="button"
                  className="btn btn-primary"
                  onClick={() => {
                    const key = `${editingProfileItem.providerId}:${editingProfileItem.id}`;
                    const nextProfile: GameProfileOverride = {
                      resolution: (profileRes || null) as StreamResolution | null,
                      targetFps: profileFps ? Number(profileFps) : null,
                      bitrateMbps: profileBitrate ? Number(profileBitrate) : null,
                      preferHdr10: profileHdr === 'inherit' ? null : profileHdr === 'on'
                    };
                    onSaveGameProfile?.(key, nextProfile);
                    setEditingProfileItem(null);
                  }}
                >
                  Save Profile
                </button>
              </div>
            </div>
          </div>
        </div>
      )}
    </>
  );
};

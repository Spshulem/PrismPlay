import React from 'react';
import { Clock, Play, Star, Tv } from 'lucide-react';
import type { CatalogItem, ManualHostEntry, ProviderDescriptor, ProviderId } from '../types';

interface Props {
  providers: ProviderDescriptor[];
  recents: CatalogItem[];
  favorites: CatalogItem[];
  hosts: ManualHostEntry[];
  gfnSignedIn: boolean;
  onSelectProvider: (id: ProviderId) => void;
  onLaunchItem: (item: CatalogItem) => void;
  onClearRecents: () => void;
  onOpenSelfTest: () => void;
}

export const HomeHubView: React.FC<Props> = ({
  providers,
  recents,
  favorites,
  hosts,
  gfnSignedIn,
  onSelectProvider,
  onLaunchItem,
  onClearRecents,
  onOpenSelfTest
}) => {
  const providerName = (id: ProviderId) =>
    providers.find((p) => p.id === id)?.displayName ?? id;

  return (
    <>
      <div
        className="glass-card"
        style={{
          display: 'flex',
          alignItems: 'center',
          justifyContent: 'space-between',
          gap: 16,
          background:
            'linear-gradient(120deg, rgba(56,189,248,0.16), rgba(99,102,241,0.14) 55%, rgba(15,23,36,0.9))'
        }}
      >
        <div>
          <div style={{ fontSize: 18, fontWeight: 700, marginBottom: 4 }}>
            PrismPlay Unified Cloud &amp; Remote Hub
          </div>
          <div style={{ fontSize: 13, color: 'var(--text-muted)' }}>
            Controller-ready for Linux Desktop, Steam Deck Gaming Mode, and Windows — up to 5K 120Hz 10-bit HDR.
          </div>
        </div>
        <button
          type="button"
          className="btn btn-primary"
          data-focusable="true"
          onClick={onOpenSelfTest}
        >
          <Tv size={15} />
          5K / 120Hz Video Lab
        </button>
      </div>

      {recents.length > 0 && (
        <section>
          <div
            style={{
              display: 'flex',
              justifyContent: 'space-between',
              alignItems: 'center',
              marginBottom: 10
            }}
          >
            <h3 style={{ margin: 0, display: 'flex', alignItems: 'center', gap: 8 }}>
              <Clock size={16} color="var(--accent)" />
              Recently Played
            </h3>
            <button
              type="button"
              className="btn"
              data-focusable="true"
              onClick={onClearRecents}
            >
              Clear
            </button>
          </div>
          <div className="horizontal-strip">
            {recents.map((item) => (
              <button
                key={`${item.providerId}-${item.id}`}
                type="button"
                className="glass-card"
                data-focusable="true"
                onClick={() => onLaunchItem(item)}
                style={{
                  display: 'flex',
                  alignItems: 'center',
                  gap: 10,
                  textAlign: 'left',
                  cursor: 'pointer',
                  color: 'inherit'
                }}
              >
                {item.artworkUrl ? (
                  <img
                    src={item.artworkUrl}
                    alt={item.title}
                    style={{ width: 38, height: 38, borderRadius: 8, objectFit: 'cover' }}
                  />
                ) : (
                  <Clock size={20} color="var(--accent)" />
                )}
                <div style={{ flex: 1, minWidth: 0 }}>
                  <div
                    style={{
                      fontWeight: 600,
                      fontSize: 13.5,
                      whiteSpace: 'nowrap',
                      overflow: 'hidden',
                      textOverflow: 'ellipsis'
                    }}
                  >
                    {item.title}
                  </div>
                  <div style={{ fontSize: 11.5, color: 'var(--text-muted)' }}>
                    {providerName(item.providerId)}
                  </div>
                </div>
                <Play size={14} color="var(--accent)" />
              </button>
            ))}
          </div>
        </section>
      )}

      {favorites.length > 0 && (
        <section>
          <h3 style={{ margin: '0 0 10px', display: 'flex', alignItems: 'center', gap: 8 }}>
            <Star size={16} color="#fbbf24" />
            Pinned Favorites
          </h3>
          <div className="horizontal-strip">
            {favorites.map((item) => (
              <button
                key={`fav-${item.providerId}-${item.id}`}
                type="button"
                className="glass-card"
                data-focusable="true"
                onClick={() => onLaunchItem(item)}
                style={{
                  display: 'flex',
                  alignItems: 'center',
                  gap: 10,
                  textAlign: 'left',
                  cursor: 'pointer',
                  color: 'inherit'
                }}
              >
                {item.artworkUrl ? (
                  <img
                    src={item.artworkUrl}
                    alt={item.title}
                    style={{ width: 38, height: 38, borderRadius: 8, objectFit: 'cover' }}
                  />
                ) : (
                  <Star size={20} color="#fbbf24" />
                )}
                <div style={{ flex: 1, minWidth: 0 }}>
                  <div
                    style={{
                      fontWeight: 600,
                      fontSize: 13.5,
                      whiteSpace: 'nowrap',
                      overflow: 'hidden',
                      textOverflow: 'ellipsis'
                    }}
                  >
                    {item.title}
                  </div>
                  <div style={{ fontSize: 11.5, color: 'var(--text-muted)' }}>
                    {item.subtitle}
                  </div>
                </div>
                <Play size={14} color="var(--accent)" />
              </button>
            ))}
          </div>
        </section>
      )}

      <section>
        <h3 style={{ margin: '0 0 12px' }}>Streaming Services</h3>
        <div className="grid-cards">
          {providers.map((p) => {
            const pairedCount = hosts.filter((h) => h.providerId === p.id && h.isPaired).length;
            const connected =
              (p.id === 'geforceNow' && gfnSignedIn) || pairedCount > 0;
            const portalOnly = !p.supportsCatalog && Boolean(p.portalUrl);

            return (
              <button
                key={p.id}
                type="button"
                className="glass-card"
                data-focusable="true"
                onClick={() => onSelectProvider(p.id)}
                style={{
                  textAlign: 'left',
                  cursor: 'pointer',
                  color: 'inherit',
                  display: 'flex',
                  flexDirection: 'column',
                  gap: 8
                }}
              >
                <div
                  style={{
                    display: 'flex',
                    justifyContent: 'space-between',
                    alignItems: 'center'
                  }}
                >
                  <span
                    className="pill"
                    style={{
                      background: `${p.accentHex}28`,
                      color: p.accentHex
                    }}
                  >
                    {p.shortTag}
                  </span>
                  {connected ? (
                    <span className="pill green">Connected</span>
                  ) : portalOnly ? (
                    <span className="pill">Web Portal</span>
                  ) : (
                    <span className="pill warn">{p.maxResolutionLabel}</span>
                  )}
                </div>
                <div style={{ fontWeight: 700, fontSize: 15 }}>{p.displayName}</div>
                <div style={{ fontSize: 12.5, color: 'var(--text-muted)', lineHeight: 1.4 }}>
                  {p.subtitle}
                </div>
              </button>
            );
          })}
        </div>
      </section>
    </>
  );
};

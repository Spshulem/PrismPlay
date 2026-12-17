import React from 'react';
import { ExternalLink, Heart, ShieldCheck } from 'lucide-react';

export const AboutView: React.FC = () => {
  const open = (url: string) => void window.prism?.openExternal(url);

  return (
    <div style={{ display: 'flex', flexDirection: 'column', gap: 16, maxWidth: 760 }}>
      <div className="glass-card" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
        <h2 style={{ margin: 0 }}>PrismPlay</h2>
        <div style={{ color: 'var(--text-muted)', fontSize: 13.5 }}>
          Version 1.0.0 · Built by Spencer Shulem · Context Limit · 100% MIT Open Source
        </div>
        <p style={{ margin: '6px 0 0', fontSize: 13.5, lineHeight: 1.55, color: 'var(--text-muted)' }}>
          Independent, unofficial open-source game streaming client uniting GeForce NOW, Xbox Cloud
          &amp; Remote Play, PlayStation Remote Play, Boosteroid, Amazon Luna, and Moonlight/Sunshine.
          All trademarks belong to their respective owners. Zero subscriptions, zero telemetry, zero ads.
        </p>
        <div style={{ display: 'flex', gap: 10, flexWrap: 'wrap', marginTop: 6 }}>
          <button
            type="button"
            className="btn btn-primary"
            data-focusable="true"
            onClick={() => open('https://github.com/Spshulem/PrismPlay')}
          >
            <ExternalLink size={14} /> GitHub Repository
          </button>
          <button
            type="button"
            className="btn"
            data-focusable="true"
            onClick={() => open('https://github.com/Spshulem/PrismPlay/issues')}
          >
            <ExternalLink size={14} /> Report Issue
          </button>
          <button
            type="button"
            className="btn"
            data-focusable="true"
            onClick={() => open('https://github.com/Spshulem/PrismPlay/blob/main/PRIVACY.md')}
          >
            <ShieldCheck size={14} /> Privacy Policy
          </button>
        </div>
      </div>

      <div className="glass-card" style={{ display: 'flex', alignItems: 'center', justifyContent: 'space-between', gap: 12 }}>
        <div>
          <div style={{ fontWeight: 700, display: 'flex', alignItems: 'center', gap: 6 }}>
            <Heart size={16} color="#fb7185" />
            Support Open-Source Development
          </div>
          <div style={{ fontSize: 12.5, color: 'var(--text-muted)', marginTop: 4 }}>
            PrismPlay is free forever across macOS, iOS, visionOS, Apple TV, Linux, Steam Deck, Windows, and Android.
          </div>
        </div>
        <button
          type="button"
          className="btn"
          data-focusable="true"
          onClick={() => open('https://github.com/sponsors/Spshulem')}
        >
          Tip / Sponsor
        </button>
      </div>
    </div>
  );
};

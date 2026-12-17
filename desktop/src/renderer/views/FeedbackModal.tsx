import React, { useState } from 'react';
import { MessageSquarePlus, X } from 'lucide-react';
import type { PlatformInfo, StreamQualityConfig } from '../types';

interface Props {
  platform: PlatformInfo | null;
  quality: StreamQualityConfig;
  initialService?: string;
  onClose: () => void;
}

export const FeedbackModal: React.FC<Props> = ({
  platform,
  quality,
  initialService,
  onClose
}) => {
  const [category, setCategory] = useState('general');
  const [message, setMessage] = useState('');
  const [reporterName, setReporterName] = useState('');
  const [contactEmail, setContactEmail] = useState('');
  const [relatedService, setRelatedService] = useState(initialService ?? '');
  const [submitting, setSubmitting] = useState(false);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!window.prism) return;
    setSubmitting(true);
    setStatusMsg(null);
    try {
      const res = await window.prism.rpc<{ ok: boolean; status: number; detail: string }>(
        'submit_feedback',
        {
          category,
          message,
          reporterName: reporterName || null,
          contactEmail: contactEmail || null,
          relatedService: relatedService || null,
          diagnostics: {
            appVersion: '1.0.0',
            platform: platform?.isSteamDeck
              ? 'Linux (Steam Deck)'
              : `${platform?.os ?? 'desktop'} (${platform?.arch ?? 'unknown'})`,
            osVersion: platform?.os ?? 'desktop',
            qualitySummary: `${quality.resolution} @ ${quality.targetFps}Hz ${quality.videoCodec}`
          }
        }
      );
      if (res.ok) {
        setStatusMsg('Sent to Spencer Shulem · Context Limit workspace. Thank you!');
        setMessage('');
      } else {
        setStatusMsg(`Server returned HTTP ${res.status}: ${res.detail.slice(0, 120)}`);
      }
    } catch (err) {
      setStatusMsg(err instanceof Error ? err.message : 'Failed to submit feedback');
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <div className="modal-backdrop">
      <form className="modal-panel" onSubmit={handleSubmit}>
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
          <h3 style={{ margin: 0, display: 'flex', alignItems: 'center', gap: 8 }}>
            <MessageSquarePlus size={18} color="var(--accent)" />
            Send Feedback to Context Limit
          </h3>
          <button type="button" className="btn" data-focusable="true" onClick={onClose}>
            <X size={15} />
          </button>
        </div>

        <select className="input-box" value={category} onChange={(e) => setCategory(e.target.value)}>
          <option value="general">General Feedback</option>
          <option value="bug_report">Bug Report</option>
          <option value="streaming_issue">Streaming Quality</option>
          <option value="controller_input">Controller &amp; Steam Deck Input</option>
          <option value="feature_request">Feature Idea</option>
        </select>

        <input
          className="input-box"
          placeholder="Service (optional, e.g. GeForce NOW, Steam Deck)"
          value={relatedService}
          onChange={(e) => setRelatedService(e.target.value)}
        />

        <textarea
          className="input-box"
          rows={4}
          placeholder="Describe what worked or what broke..."
          value={message}
          onChange={(e) => setMessage(e.target.value)}
          required
        />

        <div style={{ display: 'grid', gridTemplateColumns: '1fr 1fr', gap: 8 }}>
          <input
            className="input-box"
            placeholder="Your name (optional)"
            value={reporterName}
            onChange={(e) => setReporterName(e.target.value)}
          />
          <input
            className="input-box"
            placeholder="Email (optional)"
            value={contactEmail}
            onChange={(e) => setContactEmail(e.target.value)}
          />
        </div>

        {statusMsg && (
          <div style={{ fontSize: 12.5, color: 'var(--accent)' }}>{statusMsg}</div>
        )}

        <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 8 }}>
          <button type="button" className="btn" onClick={onClose}>
            Close
          </button>
          <button type="submit" className="btn btn-primary" disabled={submitting}>
            {submitting ? 'Sending...' : 'Send Feedback'}
          </button>
        </div>
      </form>
    </div>
  );
};

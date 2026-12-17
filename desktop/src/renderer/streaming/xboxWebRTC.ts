import type { LiveStreamMetrics } from './gfnWebRTC';

export class XboxWebRTCSession {
  private pc: RTCPeerConnection | null = null;
  private statsTimer: number | null = null;
  private disposed = false;

  public async start(
    params: { isRemote: boolean; titleId?: string; consoleId?: string },
    callbacks: {
      onStatus: (text: string) => void;
      onStream: (stream: MediaStream) => void;
      onMetrics: (metrics: LiveStreamMetrics) => void;
      onError: (message: string) => void;
    }
  ): Promise<void> {
    if (!window.prism) throw new Error('Prism native bridge unavailable');
    callbacks.onStatus('Starting Xbox streaming session...');
    const started = await window.prism.rpc<{ sessionUrl: string; context: Record<string, unknown> }>(
      'xbox_start_session',
      params
    );
    if (this.disposed) return;

    const pc = new RTCPeerConnection({ iceServers: [{ urls: 'stun:stun.l.google.com:19302' }] });
    this.pc = pc;
    pc.addTransceiver('video', { direction: 'recvonly' });
    pc.addTransceiver('audio', { direction: 'recvonly' });
    pc.createDataChannel('control');
    pc.createDataChannel('input');
    pc.createDataChannel('message');

    pc.ontrack = (ev) => {
      if (ev.streams[0]) callbacks.onStream(ev.streams[0]);
      else callbacks.onStream(new MediaStream([ev.track]));
    };

    const localCandidates: { candidate: string; sdpMid: string; sdpMLineIndex: number }[] = [];
    pc.onicecandidate = (ev) => {
      if (ev.candidate && ev.candidate.candidate) {
        localCandidates.push({
          candidate: ev.candidate.candidate,
          sdpMid: ev.candidate.sdpMid ?? '0',
          sdpMLineIndex: ev.candidate.sdpMLineIndex ?? 0
        });
      }
    };

    const offer = await pc.createOffer();
    await pc.setLocalDescription(offer);

    callbacks.onStatus('Negotiating Xbox WebRTC SDP...');
    const answer = await window.prism.rpc<{ sdp: string }>('xbox_exchange_sdp', {
      sessionUrl: started.sessionUrl,
      context: started.context,
      offerSdp: offer.sdp
    });
    if (this.disposed) return;
    await pc.setRemoteDescription({ type: 'answer', sdp: answer.sdp });

    const remoteIce = await window.prism.rpc<{
      candidates: { candidate?: string; sdpMid?: string; sdpMLineIndex?: number }[];
    }>('xbox_exchange_ice', {
      sessionUrl: started.sessionUrl,
      context: started.context,
      candidates: localCandidates
    });
    for (const c of remoteIce.candidates ?? []) {
      if (c.candidate) {
        void pc.addIceCandidate({
          candidate: c.candidate,
          sdpMid: c.sdpMid ?? '0',
          sdpMLineIndex: c.sdpMLineIndex ?? 0
        });
      }
    }

    callbacks.onStatus('Streaming Xbox');
    this.statsTimer = window.setInterval(async () => {
      if (this.disposed) return;
      const report = await pc.getStats();
      report.forEach((stat) => {
        if (stat.type === 'inbound-rtp' && stat.kind === 'video') {
          callbacks.onMetrics({
            width: stat.frameWidth ?? 1920,
            height: stat.frameHeight ?? 1080,
            fps: stat.framesPerSecond ?? 60,
            bitrateMbps: 15,
            rttMs: 0,
            packetLossPercent: 0,
            codecName: 'H264'
          });
        }
      });
    }, 1000);
  }

  public dispose(): void {
    this.disposed = true;
    if (this.statsTimer !== null) clearInterval(this.statsTimer);
    this.pc?.close();
  }
}

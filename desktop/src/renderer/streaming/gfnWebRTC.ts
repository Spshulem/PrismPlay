import type { StreamQualityConfig } from '../types';

export interface GfnIceServerConfig {
  urls: string[];
  username?: string | null;
  credential?: string | null;
}

export interface GfnSessionAllocation {
  sessionId: string;
  status: number;
  streamingBaseUrl: string;
  serverIp: string;
  signalingUrl: string;
  queuePosition?: number | null;
  acceptedSdrHdrMode: number;
  isInQueue: boolean;
  clientId: string;
  deviceId: string;
  iceServers: GfnIceServerConfig[];
}

export interface LiveStreamMetrics {
  width: number;
  height: number;
  fps: number;
  bitrateMbps: number;
  rttMs: number;
  packetLossPercent: number;
  codecName: string;
}

export interface GfnSessionCallbacks {
  onStatus: (text: string, queuePos?: number | null) => void;
  onStream: (stream: MediaStream) => void;
  onMetrics: (metrics: LiveStreamMetrics) => void;
  onError: (message: string) => void;
}

export function buildGfnPeerSignInUrl(signalingUrl: string, sessionId: string, peerName: string): string {
  const url = new URL(signalingUrl);
  url.pathname = (url.pathname.endsWith('/') ? url.pathname : `${url.pathname}/`) + 'sign_in';
  url.searchParams.set('peer_id', peerName);
  url.searchParams.set('version', '2');
  url.searchParams.set('peer_role', '1');
  url.searchParams.set('pairing_id', sessionId);
  return url.toString();
}

export class GfnWebRTCSession {
  private ws: WebSocket | null = null;
  private pc: RTCPeerConnection | null = null;
  private inputChannel: RTCDataChannel | null = null;
  private hbTimer: number | null = null;
  private statsTimer: number | null = null;
  private inputTimer: number | null = null;
  private allocation: GfnSessionAllocation | null = null;
  private disposed = false;
  private ackCounter = 0;
  private localPeerId = 2;
  private remotePeerId = 1;
  private protocolVersion = 3;
  private seq = 1;
  private readonly peerName = `peer-${Math.floor(Math.random() * 1e9)}`;

  constructor(
    private readonly quality: StreamQualityConfig,
    private readonly callbacks: GfnSessionCallbacks
  ) {}

  public async start(appId: string): Promise<void> {
    if (!window.prism) {
      throw new Error('Prism native bridge unavailable');
    }
    this.callbacks.onStatus('Allocating GeForce NOW rig...');
    let alloc = await window.prism.rpc<GfnSessionAllocation>('gfn_allocate_session', { appId });
    this.allocation = alloc;

    const maxWaitMs = 120_000;
    const startedAt = Date.now();
    while (!this.disposed && (!alloc.signalingUrl || alloc.status === 1) && Date.now() - startedAt < maxWaitMs) {
      if (alloc.isInQueue) {
        this.callbacks.onStatus(`Waiting in queue (position ${alloc.queuePosition ?? 1})...`, alloc.queuePosition);
      } else {
        this.callbacks.onStatus('Provisioning cloud GPU...');
      }
      await new Promise((r) => setTimeout(r, 1500));
      if (this.disposed) return;
      alloc = await window.prism.rpc<GfnSessionAllocation>('gfn_poll_session', {
        allocation: alloc as unknown as Record<string, unknown>
      });
      this.allocation = alloc;
      if (alloc.status === 3 || alloc.status === 6) {
        alloc = await window.prism.rpc<GfnSessionAllocation>('gfn_claim_session', {
          allocation: alloc as unknown as Record<string, unknown>,
          appId
        });
        this.allocation = alloc;
        break;
      }
      if (alloc.signalingUrl && alloc.status === 2) break;
    }

    if (this.disposed) return;
    if (!alloc.signalingUrl) {
      throw new Error('CloudMatch did not return a WebRTC signaling endpoint');
    }

    this.callbacks.onStatus('Connecting signaling & negotiating WebRTC...');
    await this.connectSignaling(alloc);
  }

  private async connectSignaling(alloc: GfnSessionAllocation): Promise<void> {
    const wsUrl = buildGfnPeerSignInUrl(alloc.signalingUrl, alloc.sessionId, this.peerName);
    const ws = new WebSocket(wsUrl, [`x-nv-sessionid.${alloc.sessionId}`]);
    this.ws = ws;

    const iceServers: RTCIceServer[] = alloc.iceServers.map((s) => ({
      urls: s.urls,
      ...(s.username ? { username: s.username } : {}),
      ...(s.credential ? { credential: s.credential } : {})
    }));

    const pc = new RTCPeerConnection({ iceServers });
    this.pc = pc;

    pc.ontrack = (ev) => {
      if (ev.streams[0]) {
        this.callbacks.onStream(ev.streams[0]);
      } else {
        const stream = new MediaStream([ev.track]);
        this.callbacks.onStream(stream);
      }
    };

    pc.ondatachannel = (ev) => {
      if (ev.channel.label.toLowerCase().includes('input') || !this.inputChannel) {
        this.attachInputChannel(ev.channel);
      }
    };

    pc.onicecandidate = (ev) => {
      if (!ev.candidate || !ev.candidate.candidate) return;
      if (ev.candidate.candidate.toLowerCase().includes(' tcp ')) return;
      this.sendPeerMsg({
        candidate: ev.candidate.candidate,
        sdpMid: ev.candidate.sdpMid,
        sdpMLineIndex: ev.candidate.sdpMLineIndex
      });
    };

    this.startStatsPolling(pc);

    ws.onopen = () => {
      this.ackCounter += 1;
      const [w, h] = [this.quality.displayNativeWidth || 1920, this.quality.displayNativeHeight || 1080];
      ws.send(
        JSON.stringify({
          ackid: this.ackCounter,
          peer_info: {
            browser: 'Chrome',
            browserVersion: '131',
            connected: true,
            id: this.localPeerId,
            name: this.peerName,
            peerRole: 1,
            resolution: `${w}x${h}`,
            version: 2
          }
        })
      );
      this.hbTimer = window.setInterval(() => {
        if (ws.readyState === WebSocket.OPEN) {
          ws.send(JSON.stringify({ hb: 1 }));
        }
      }, 5000);
    };

    ws.onmessage = async (event) => {
      if (typeof event.data !== 'string') return;
      let root: Record<string, unknown>;
      try {
        root = JSON.parse(event.data) as Record<string, unknown>;
      } catch {
        return;
      }
      if (typeof root.ackid === 'number') {
        ws.send(JSON.stringify({ ack: root.ackid }));
      }
      if ('hb' in root) {
        ws.send(JSON.stringify({ hb: 1 }));
        return;
      }
      const peerInfo = root.peer_info as { id?: number; name?: string } | undefined;
      if (peerInfo && typeof peerInfo.id === 'number') {
        if (peerInfo.name === this.peerName) this.localPeerId = peerInfo.id;
        else if (peerInfo.id !== this.localPeerId) this.remotePeerId = peerInfo.id;
      }
      const peerMsg = root.peer_msg as { from?: number; msg?: string } | undefined;
      if (!peerMsg?.msg) return;
      if (typeof peerMsg.from === 'number' && peerMsg.from !== this.localPeerId) {
        this.remotePeerId = peerMsg.from;
      }
      let payload: { type?: string; sdp?: string; nvstSdp?: string; candidate?: string; sdpMid?: string; sdpMLineIndex?: number };
      try {
        payload = JSON.parse(peerMsg.msg) as typeof payload;
      } catch {
        return;
      }

      if (payload.type === 'offer' && payload.sdp) {
        try {
          const munged = await window.prism!.rpc<{ sdp: string }>('gfn_munge_sdp', {
            sdp: payload.sdp,
            codec: this.quality.videoCodec,
            preferHdr10: this.quality.preferHdr10,
            bitrateKbps: Math.min(150, Math.max(5, this.quality.bitrateMbps)) * 1000
          });
          await pc.setRemoteDescription({ type: 'offer', sdp: munged.sdp });
          const answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          this.sendPeerMsg({
            type: 'answer',
            sdp: answer.sdp,
            ...(payload.nvstSdp ? { nvstSdp: payload.nvstSdp } : {})
          });
          this.callbacks.onStatus('Streaming');
        } catch (err) {
          this.callbacks.onError(err instanceof Error ? err.message : 'Failed WebRTC offer/answer');
        }
      } else if (payload.candidate) {
        void pc.addIceCandidate({
          candidate: payload.candidate,
          sdpMid: payload.sdpMid ?? '0',
          sdpMLineIndex: payload.sdpMLineIndex ?? 0
        });
      }
    };

    ws.onerror = () => {
      this.callbacks.onError('Signaling WebSocket error');
    };
  }

  private attachInputChannel(ch: RTCDataChannel): void {
    this.inputChannel = ch;
    ch.binaryType = 'arraybuffer';
    ch.onmessage = (ev) => {
      if (ev.data instanceof ArrayBuffer) {
        const bytes = new Uint8Array(ev.data);
        if (bytes.length >= 4 && (bytes[0] | (bytes[1] << 8)) === 526) {
          this.protocolVersion = bytes[2] | (bytes[3] << 8);
          // Acknowledge NVST heartbeat (4-byte LE 2)
          ch.send(new Uint8Array([2, 0, 0, 0]));
        }
      }
    };
    this.inputTimer = window.setInterval(() => {
      if (ch.readyState !== 'open' || !window.prism) return;
      const pads = navigator.getGamepads?.() ?? [];
      const pad = Array.from(pads).find((p): p is Gamepad => Boolean(p && p.connected));
      if (!pad) return;
      let buttons = 0;
      const map: [number, number][] = [
        [0, 0x1000], [1, 0x2000], [2, 0x4000], [3, 0x8000],
        [4, 0x0100], [5, 0x0200], [8, 0x0020], [9, 0x0010],
        [10, 0x0040], [11, 0x0080], [12, 0x0001], [13, 0x0002],
        [14, 0x0004], [15, 0x0008]
      ];
      for (const [idx, bit] of map) {
        if (pad.buttons[idx]?.pressed) buttons |= bit;
      }
      this.seq = (this.seq + 1) & 0xffff;
      void window.prism
        .rpc<{ bytes: number[] }>('gfn_encode_gamepad', {
          sequence: this.seq,
          protocolVersion: this.protocolVersion,
          state: {
            controllerIndex: 0,
            buttons,
            leftTrigger: pad.buttons[6]?.value ?? 0,
            rightTrigger: pad.buttons[7]?.value ?? 0,
            leftStickX: pad.axes[0] ?? 0,
            leftStickY: pad.axes[1] ?? 0,
            rightStickX: pad.axes[2] ?? 0,
            rightStickY: pad.axes[3] ?? 0
          }
        })
        .then(({ bytes }) => {
          if (ch.readyState === 'open') ch.send(new Uint8Array(bytes));
        });
    }, 16);
  }

  private startStatsPolling(pc: RTCPeerConnection): void {
    let prevBytes = 0;
    let prevTs = 0;
    this.statsTimer = window.setInterval(async () => {
      if (this.disposed) return;
      const report = await pc.getStats();
      let width = 0;
      let height = 0;
      let fps = 0;
      let bitrateMbps = 0;
      let rttMs = 0;
      let lossPct = 0;
      let codecId = '';
      const codecs = new Map<string, string>();

      report.forEach((stat) => {
        if (stat.type === 'codec' && typeof stat.mimeType === 'string') {
          codecs.set(stat.id, stat.mimeType.replace('video/', '').toUpperCase());
        } else if (stat.type === 'candidate-pair' && stat.state === 'succeeded') {
          if (typeof stat.currentRoundTripTime === 'number') {
            rttMs = stat.currentRoundTripTime * 1000;
          }
        } else if (stat.type === 'inbound-rtp' && stat.kind === 'video') {
          width = stat.frameWidth ?? 0;
          height = stat.frameHeight ?? 0;
          fps = stat.framesPerSecond ?? 0;
          codecId = stat.codecId ?? '';
          const totalPkts = (stat.packetsReceived ?? 0) + (stat.packetsLost ?? 0);
          lossPct = totalPkts > 0 ? ((stat.packetsLost ?? 0) / totalPkts) * 100 : 0;
          if (prevTs > 0 && stat.timestamp > prevTs) {
            const deltaBytes = (stat.bytesReceived ?? 0) - prevBytes;
            const deltaSec = (stat.timestamp - prevTs) / 1000;
            bitrateMbps = Math.max(0, (deltaBytes * 8) / (deltaSec * 1_000_000));
          }
          prevBytes = stat.bytesReceived ?? 0;
          prevTs = stat.timestamp;
        }
      });

      this.callbacks.onMetrics({
        width,
        height,
        fps,
        bitrateMbps,
        rttMs,
        packetLossPercent: lossPct,
        codecName: codecs.get(codecId) ?? 'H265'
      });
    }, 1000);
  }

  public sendMouseEvent(event: Record<string, unknown>): void {
    const ch = this.inputChannel;
    if (!ch || ch.readyState !== 'open' || !window.prism) return;
    void window.prism
      .rpc<{ bytes: number[] }>('gfn_encode_mouse', {
        protocolVersion: this.protocolVersion,
        event
      })
      .then(({ bytes }) => {
        if (ch.readyState === 'open') ch.send(new Uint8Array(bytes));
      });
  }

  public sendKeyboardEvent(keyCode: number, isDown: boolean, modifiers: number): void {
    const ch = this.inputChannel;
    if (!ch || ch.readyState !== 'open' || !window.prism) return;
    void window.prism
      .rpc<{ bytes: number[] }>('gfn_encode_keyboard', {
        protocolVersion: this.protocolVersion,
        event: { keyCode, isDown, modifiers }
      })
      .then(({ bytes }) => {
        if (ch.readyState === 'open') ch.send(new Uint8Array(bytes));
      });
  }

  public async sendTextToChat(
    text: string,
    pressEnterBefore: boolean,
    pressEnterAfter: boolean
  ): Promise<void> {
    const ch = this.inputChannel;
    if (!ch || ch.readyState !== 'open' || !window.prism) return;
    const { packets } = await window.prism.rpc<{ packets: number[][] }>('gfn_encode_text', {
      text,
      pressEnterBefore,
      pressEnterAfter,
      protocolVersion: this.protocolVersion
    });
    for (const pkt of packets) {
      if (ch.readyState !== 'open') break;
      ch.send(new Uint8Array(pkt));
      await new Promise((r) => setTimeout(r, 14));
    }
  }

  private sendPeerMsg(payload: Record<string, unknown>): void {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) return;
    this.ackCounter += 1;
    this.ws.send(
      JSON.stringify({
        ackid: this.ackCounter,
        peer_msg: {
          from: this.localPeerId,
          to: this.remotePeerId,
          msg: JSON.stringify(payload)
        }
      })
    );
  }

  public dispose(): void {
    this.disposed = true;
    if (this.hbTimer !== null) clearInterval(this.hbTimer);
    if (this.statsTimer !== null) clearInterval(this.statsTimer);
    if (this.inputTimer !== null) clearInterval(this.inputTimer);
    this.inputChannel?.close();
    this.ws?.close();
    this.pc?.close();
    if (this.allocation && window.prism) {
      void window.prism.rpc('gfn_stop_session', {
        allocation: this.allocation as unknown as Record<string, unknown>
      });
    }
  }
}

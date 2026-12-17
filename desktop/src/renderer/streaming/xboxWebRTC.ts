import { triggerDualRumble } from '../hooks/useGamepadNav';
import type { LiveStreamMetrics } from './gfnWebRTC';

export class XboxWebRTCSession {
  private pc: RTCPeerConnection | null = null;
  private statsTimer: number | null = null;
  private inputTimer: number | null = null;
  private controlCh: RTCDataChannel | null = null;
  private inputCh: RTCDataChannel | null = null;
  private disposed = false;
  private seq = 1;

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
    const controlCh = pc.createDataChannel('control');
    const inputCh = pc.createDataChannel('input');
    pc.createDataChannel('message');
    this.controlCh = controlCh;
    this.inputCh = inputCh;
    inputCh.binaryType = 'arraybuffer';

    controlCh.onopen = async () => {
      try {
        const msgs = await window.prism!.rpc<{ authJson: string; gamepadAddedJson: string }>(
          'xbox_control_messages',
          { controllerIndex: 0 }
        );
        if (controlCh.readyState === 'open') {
          controlCh.send(msgs.authJson);
          controlCh.send(msgs.gamepadAddedJson);
        }
      } catch {
        // Ignore control init failure
      }
    };

    inputCh.onmessage = async (ev) => {
      if (!(ev.data instanceof ArrayBuffer) || !window.prism) return;
      try {
        const { command } = await window.prism.rpc<{
          command: { leftMotor: number; rightMotor: number; durationSeconds: number } | null;
        }>('xbox_decode_vibration', { bytes: Array.from(new Uint8Array(ev.data)) });
        if (command) {
          triggerDualRumble(command.leftMotor, command.rightMotor, command.durationSeconds * 1000);
        }
      } catch {
        // Ignore non-vibration packets
      }
    };

    this.inputTimer = window.setInterval(() => {
      if (this.disposed || inputCh.readyState !== 'open' || !window.prism) return;
      const pads = navigator.getGamepads?.() ?? [];
      const pad = Array.from(pads).find((p): p is Gamepad => Boolean(p && p.connected));
      if (!pad) return;
      let buttons = 0;
      const map: [number, number][] = [
        [0, 0x1000], [1, 0x2000], [2, 0x4000], [3, 0x8000],
        [4, 0x0100], [5, 0x0200], [8, 0x0020], [9, 0x0010],
        [10, 0x0040], [11, 0x0080], [12, 0x0001], [13, 0x0002],
        [14, 0x0004], [15, 0x0008], [16, 0x0400]
      ];
      for (const [idx, bit] of map) {
        if (pad.buttons[idx]?.pressed) buttons |= bit;
      }
      this.seq += 1;
      void window.prism
        .rpc<{ bytes: number[] }>('xbox_encode_gamepad', {
          sequence: this.seq,
          timestampMs: performance.now(),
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
          if (inputCh.readyState === 'open') inputCh.send(new Uint8Array(bytes));
        });
    }, 16);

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
      let rttMs = 0;
      let width = 1920;
      let height = 1080;
      let fps = 60;
      let lossPct = 0;
      report.forEach((stat) => {
        if (stat.type === 'candidate-pair' && stat.state === 'succeeded' && typeof stat.currentRoundTripTime === 'number') {
          rttMs = stat.currentRoundTripTime * 1000;
        } else if (stat.type === 'inbound-rtp' && stat.kind === 'video') {
          width = stat.frameWidth ?? 1920;
          height = stat.frameHeight ?? 1080;
          fps = stat.framesPerSecond ?? 60;
          const total = (stat.packetsReceived ?? 0) + (stat.packetsLost ?? 0);
          lossPct = total > 0 ? ((stat.packetsLost ?? 0) / total) * 100 : 0;
        }
      });
      callbacks.onMetrics({
        width,
        height,
        fps,
        bitrateMbps: 15,
        rttMs,
        packetLossPercent: lossPct,
        codecName: 'H264'
      });
    }, 1000);
  }

  public dispose(): void {
    this.disposed = true;
    if (this.statsTimer !== null) clearInterval(this.statsTimer);
    if (this.inputTimer !== null) clearInterval(this.inputTimer);
    this.controlCh?.close();
    this.inputCh?.close();
    this.pc?.close();
  }
}

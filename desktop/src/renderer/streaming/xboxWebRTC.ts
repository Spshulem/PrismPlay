import { triggerDualRumble } from '../hooks/useGamepadNav';
import type { LiveStreamMetrics } from './gfnWebRTC';
import {
  decodeXboxVibration,
  encodeXboxGamepadReport,
  extractGamepadInput,
  XBOX_GAMEPAD_BUTTON_MAP,
  type BinaryGamepadInput
} from './inputCodecs';

export class XboxWebRTCSession {
  private pc: RTCPeerConnection | null = null;
  private statsTimer: number | null = null;
  private inputTimer: number | null = null;
  private controlCh: RTCDataChannel | null = null;
  private inputCh: RTCDataChannel | null = null;
  private readonly inputScratch = new Uint8Array(38);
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

    inputCh.onmessage = (ev) => {
      if (!(ev.data instanceof ArrayBuffer)) return;
      const command = decodeXboxVibration(new Uint8Array(ev.data));
      if (command) {
        triggerDualRumble(command.durationSeconds * 1000, command.rightMotor, command.leftMotor);
      }
    };

    let lastState: BinaryGamepadInput | null = null;
    let lastSentMs = 0;
    this.inputTimer = window.setInterval(() => {
      if (this.disposed || inputCh.readyState !== 'open') return;
      const pads = navigator.getGamepads?.() ?? [];
      let pad: Gamepad | undefined;
      for (let i = 0; i < pads.length; i++) {
        const candidate = pads[i];
        if (candidate && candidate.connected) {
          pad = candidate;
          break;
        }
      }
      if (!pad) return;
      const state = extractGamepadInput(pad, XBOX_GAMEPAD_BUTTON_MAP);
      const now = performance.now();
      const changed =
        !lastState ||
        lastState.buttons !== state.buttons ||
        lastState.leftTrigger !== state.leftTrigger ||
        lastState.rightTrigger !== state.rightTrigger ||
        lastState.leftStickX !== state.leftStickX ||
        lastState.leftStickY !== state.leftStickY ||
        lastState.rightStickX !== state.rightStickX ||
        lastState.rightStickY !== state.rightStickY;
      if (!changed && now - lastSentMs < 100) return;
      lastState = state;
      lastSentMs = now;
      this.seq += 1;
      inputCh.send(encodeXboxGamepadReport(state, this.seq, now, this.inputScratch));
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

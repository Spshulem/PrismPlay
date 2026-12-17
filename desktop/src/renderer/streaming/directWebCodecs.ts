import type { LiveStreamMetrics } from './gfnWebRTC';

export class DirectWebCodecsSession {
  private ws: WebSocket | null = null;
  private decoder: VideoDecoder | null = null;
  private disposed = false;
  private frameCounter = 0;
  private tsUs = 0;

  constructor(
    private readonly canvas: HTMLCanvasElement,
    private readonly codec: 'h264' | 'hevc',
    private readonly callbacks: {
      onStatus: (text: string) => void;
      onFirstFrame: () => void;
      onMetrics: (metrics: LiveStreamMetrics) => void;
    }
  ) {}

  public start(wsUrl: string): void {
    if (typeof VideoDecoder === 'undefined') {
      this.callbacks.onStatus('WebCodecs VideoDecoder unavailable in this runtime.');
      return;
    }

    const ctx = this.canvas.getContext('2d', { alpha: false, desynchronized: true });
    let firstFrameDelivered = false;
    let windowStart = performance.now();
    let renderedInWindow = 0;

    this.decoder = new VideoDecoder({
      output: (frame: VideoFrame) => {
        if (!firstFrameDelivered) {
          firstFrameDelivered = true;
          this.callbacks.onFirstFrame();
        }
        if (ctx) {
          if (
            this.canvas.width !== frame.displayWidth ||
            this.canvas.height !== frame.displayHeight
          ) {
            this.canvas.width = frame.displayWidth;
            this.canvas.height = frame.displayHeight;
          }
          ctx.drawImage(frame, 0, 0, this.canvas.width, this.canvas.height);
        }
        renderedInWindow += 1;
        const now = performance.now();
        if (now - windowStart >= 1000) {
          const fps = Math.round((renderedInWindow * 1000) / (now - windowStart));
          this.callbacks.onMetrics({
            width: frame.displayWidth,
            height: frame.displayHeight,
            fps,
            bitrateMbps: 35,
            rttMs: 2,
            packetLossPercent: 0,
            codecName: this.codec.toUpperCase()
          });
          renderedInWindow = 0;
          windowStart = now;
        }
        frame.close();
      },
      error: (err) => {
        this.callbacks.onStatus(`WebCodecs decode notice: ${err.message}`);
      }
    });

    this.decoder.configure({
      codec: this.codec === 'hevc' ? 'hev1.2.4.L153.B0' : 'avc1.640034',
      optimizeForLatency: true
    });

    const ws = new WebSocket(wsUrl);
    ws.binaryType = 'arraybuffer';
    this.ws = ws;

    ws.onmessage = (ev) => {
      if (this.disposed || !(ev.data instanceof ArrayBuffer) || !this.decoder) return;
      const bytes = new Uint8Array(ev.data);
      const isKey = this.isKeyframe(bytes);
      if (this.frameCounter === 0 && !isKey) return;
      if (!isKey && this.decoder.decodeQueueSize > 2) return;
      this.frameCounter += 1;
      this.tsUs += 8333;
      try {
        this.decoder.decode(
          new EncodedVideoChunk({
            type: isKey ? 'key' : 'delta',
            timestamp: this.tsUs,
            data: bytes
          })
        );
      } catch {
        // Ignore malformed partial units during stream join
      }
    };
  }

  private isKeyframe(data: Uint8Array): boolean {
    const limit = Math.min(data.length, 512);
    for (let i = 0; i + 3 < limit; i++) {
      if (data[i] === 0 && data[i + 1] === 0) {
        let hdr = -1;
        if (data[i + 2] === 1) {
          hdr = data[i + 3];
          i += 3;
        } else if (data[i + 2] === 0 && i + 4 < limit && data[i + 3] === 1) {
          hdr = data[i + 4];
          i += 4;
        }
        if (hdr >= 0) {
          if (this.codec === 'h264' && (hdr & 0x1f) === 5) return true;
          if (this.codec === 'hevc') {
            const naluType = (hdr >> 1) & 0x3f;
            if (naluType >= 16 && naluType <= 21) return true;
          }
        }
      }
    }
    return false;
  }

  public dispose(): void {
    this.disposed = true;
    this.ws?.close();
    try {
      this.decoder?.close();
    } catch {
      // Ignore already-closed decoder
    }
  }
}

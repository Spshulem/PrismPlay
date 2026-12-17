import { spawn, type ChildProcess } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import readline from 'node:readline';

interface PendingCall {
  resolve: (value: unknown) => void;
  reject: (err: Error) => void;
  timer: NodeJS.Timeout;
}

export class RustBridge {
  private child: ChildProcess | null = null;
  private nextId = 1;
  private pending = new Map<number, PendingCall>();

  private resolveBinaryPath(): string {
    const exeName = process.platform === 'win32' ? 'prism-core-bridge.exe' : 'prism-core-bridge';
    const candidates = [
      path.join(process.resourcesPath, 'bin', exeName),
      path.resolve(__dirname, '../../../crates/target/release', exeName),
      path.resolve(__dirname, '../../../crates/target/debug', exeName)
    ];
    for (const candidate of candidates) {
      if (fs.existsSync(candidate)) {
        return candidate;
      }
    }
    throw new Error(
      `prism-core-bridge binary not found. Searched:\n${candidates.join('\n')}`
    );
  }

  private ensureStarted(): ChildProcess {
    if (this.child && !this.child.killed && this.child.exitCode === null) {
      return this.child;
    }

    const binPath = this.resolveBinaryPath();
    const proc = spawn(binPath, ['--stdio-rpc'], {
      stdio: ['pipe', 'pipe', 'pipe']
    });

    const rl = readline.createInterface({ input: proc.stdout });
    rl.on('line', (line) => {
      const trimmed = line.trim();
      if (!trimmed) return;
      try {
        const msg = JSON.parse(trimmed) as {
          id?: number;
          ok?: boolean;
          result?: unknown;
          error?: string;
        };
        if (typeof msg.id !== 'number') return;
        const entry = this.pending.get(msg.id);
        if (!entry) return;
        clearTimeout(entry.timer);
        this.pending.delete(msg.id);
        if (msg.ok) {
          entry.resolve(msg.result);
        } else {
          entry.reject(new Error(msg.error || 'Unknown Rust bridge error'));
        }
      } catch {
        // Ignore malformed stdout lines
      }
    });

    proc.on('exit', () => {
      for (const [id, entry] of this.pending.entries()) {
        clearTimeout(entry.timer);
        entry.reject(new Error('Rust bridge process exited'));
        this.pending.delete(id);
      }
      this.child = null;
    });

    this.child = proc;
    return proc;
  }

  public call<T = unknown>(
    method: string,
    params: Record<string, unknown> | unknown[] = {},
    timeoutMs = 300_000
  ): Promise<T> {
    const proc = this.ensureStarted();
    const id = this.nextId++;

    return new Promise<T>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`RPC timeout calling ${method}`));
      }, timeoutMs);

      this.pending.set(id, {
        resolve: resolve as (v: unknown) => void,
        reject,
        timer
      });

      const line = JSON.stringify({ id, method, params }) + '\n';
      proc.stdin?.write(line);
    });
  }

  public dispose(): void {
    if (this.child && !this.child.killed) {
      this.child.kill();
    }
    this.child = null;
  }
}

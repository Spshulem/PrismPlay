import { useEffect, useRef, useState } from 'react';
import type { GamepadStatus } from '../types';

export interface GamepadNavCallbacks {
  disabled?: boolean;
  onBack?: () => void;
  onNextSection?: () => void;
  onPrevSection?: () => void;
  onMenu?: () => void;
}

export function triggerDualRumble(durationMs = 120, weak = 0.35, strong = 0.5): void {
  const pads = navigator.getGamepads?.() ?? [];
  for (const pad of pads) {
    if (!pad || !pad.vibrationActuator) continue;
    void pad.vibrationActuator.playEffect('dual-rumble', {
      startDelay: 0,
      duration: durationMs,
      weakMagnitude: weak,
      strongMagnitude: strong
    });
  }
}

export function useGamepadNav(callbacks: GamepadNavCallbacks): GamepadStatus {
  const cbRef = useRef(callbacks);
  cbRef.current = callbacks;

  const initialStatus: GamepadStatus = {
    connected: false,
    name: 'No Controller',
    activeMask: 0,
    leftStickX: 0,
    leftStickY: 0,
    rightStickX: 0,
    rightStickY: 0,
    leftTrigger: 0,
    rightTrigger: 0
  };
  const [status, setStatus] = useState<GamepadStatus>(initialStatus);
  const lastStatusRef = useRef<GamepadStatus>(initialStatus);

  useEffect(() => {
    let rafId = 0;
    let lastMoveTs = 0;
    let prevButtons: boolean[] = [];

    const moveFocus = (dir: 'up' | 'down' | 'left' | 'right') => {
      const candidates = Array.from(
        document.querySelectorAll<HTMLElement>('[data-focusable="true"]')
      ).filter((el) => !el.hasAttribute('disabled') && el.offsetParent !== null);
      if (candidates.length === 0) return;

      const active = document.activeElement as HTMLElement | null;
      if (!active || !candidates.includes(active)) {
        candidates[0].focus();
        return;
      }

      const aRect = active.getBoundingClientRect();
      const ax = aRect.left + aRect.width / 2;
      const ay = aRect.top + aRect.height / 2;

      let best: HTMLElement | null = null;
      let bestScore = Number.POSITIVE_INFINITY;

      for (const el of candidates) {
        if (el === active) continue;
        const r = el.getBoundingClientRect();
        const cx = r.left + r.width / 2;
        const cy = r.top + r.height / 2;
        const dx = cx - ax;
        const dy = cy - ay;

        if (dir === 'right' && dx <= 12) continue;
        if (dir === 'left' && dx >= -12) continue;
        if (dir === 'down' && dy <= 12) continue;
        if (dir === 'up' && dy >= -12) continue;

        const primaryDist = dir === 'left' || dir === 'right' ? Math.abs(dx) : Math.abs(dy);
        const crossDist = dir === 'left' || dir === 'right' ? Math.abs(dy) : Math.abs(dx);
        const score = primaryDist + crossDist * 1.8;
        if (score < bestScore) {
          bestScore = score;
          best = el;
        }
      }

      if (best) {
        best.focus();
        best.scrollIntoView({ block: 'nearest', inline: 'nearest' });
      }
    };

    const tick = (now: number) => {
      const pads = navigator.getGamepads?.() ?? [];
      let pad: Gamepad | undefined;
      for (let i = 0; i < pads.length; i++) {
        const candidate = pads[i];
        if (candidate && candidate.connected) {
          pad = candidate;
          break;
        }
      }

      if (pad) {
        const btns = pad.buttons;
        let mask = 0;
        const pressedNow: boolean[] = new Array(btns.length);
        for (let idx = 0; idx < btns.length; idx++) {
          const pressed = Boolean(btns[idx]?.pressed);
          pressedNow[idx] = pressed;
          if (pressed) mask |= 1 << Math.min(idx, 15);
        }

        const q = (v: number) => Math.round(v * 50) / 50;
        const rawLx = pad.axes[0] ?? 0;
        const rawLy = pad.axes[1] ?? 0;
        const rawRx = pad.axes[2] ?? 0;
        const rawRy = pad.axes[3] ?? 0;
        const name = pad.id.split('(')[0].trim() || 'Controller';
        const prev = lastStatusRef.current;

        const nextStatus: GamepadStatus = cbRef.current.disabled
          ? {
              ...prev,
              connected: true,
              name,
              activeMask: mask
            }
          : {
              connected: true,
              name,
              activeMask: mask,
              leftStickX: Math.abs(rawLx) > 0.08 ? q(rawLx) : 0,
              leftStickY: Math.abs(rawLy) > 0.08 ? q(rawLy) : 0,
              rightStickX: Math.abs(rawRx) > 0.08 ? q(rawRx) : 0,
              rightStickY: Math.abs(rawRy) > 0.08 ? q(rawRy) : 0,
              leftTrigger: q(btns[6]?.value ?? 0),
              rightTrigger: q(btns[7]?.value ?? 0)
            };

        if (
          prev.connected !== nextStatus.connected ||
          prev.name !== nextStatus.name ||
          prev.activeMask !== nextStatus.activeMask ||
          prev.leftStickX !== nextStatus.leftStickX ||
          prev.leftStickY !== nextStatus.leftStickY ||
          prev.rightStickX !== nextStatus.rightStickX ||
          prev.rightStickY !== nextStatus.rightStickY ||
          prev.leftTrigger !== nextStatus.leftTrigger ||
          prev.rightTrigger !== nextStatus.rightTrigger
        ) {
          lastStatusRef.current = nextStatus;
          setStatus(nextStatus);
        }

        if (!cbRef.current.disabled) {
          const edge = (idx: number) => Boolean(pressedNow[idx] && !prevButtons[idx]);
          if (edge(0)) {
            const active = document.activeElement as HTMLElement | null;
            active?.click();
          }
          if (edge(1)) cbRef.current.onBack?.();
          if (edge(4)) cbRef.current.onPrevSection?.();
          if (edge(5)) cbRef.current.onNextSection?.();
          if (edge(9)) cbRef.current.onMenu?.();

          const dUp = pressedNow[12] || rawLy < -0.55;
          const dDown = pressedNow[13] || rawLy > 0.55;
          const dLeft = pressedNow[14] || rawLx < -0.55;
          const dRight = pressedNow[15] || rawLx > 0.55;

          if (now - lastMoveTs > 175) {
            if (dUp) {
              moveFocus('up');
              lastMoveTs = now;
            } else if (dDown) {
              moveFocus('down');
              lastMoveTs = now;
            } else if (dLeft) {
              moveFocus('left');
              lastMoveTs = now;
            } else if (dRight) {
              moveFocus('right');
              lastMoveTs = now;
            }
          }
        }
        prevButtons = pressedNow;
      } else {
        if (lastStatusRef.current.connected) {
          const disconnected: GamepadStatus = {
            ...lastStatusRef.current,
            connected: false,
            name: 'No Controller',
            activeMask: 0
          };
          lastStatusRef.current = disconnected;
          setStatus(disconnected);
        }
        prevButtons = [];
      }

      rafId = requestAnimationFrame(tick);
    };

    rafId = requestAnimationFrame(tick);
    return () => cancelAnimationFrame(rafId);
  }, []);

  return status;
}

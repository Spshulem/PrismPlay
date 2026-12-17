export interface BinaryGamepadInput {
  controllerIndex: number;
  buttons: number;
  leftTrigger: number;
  rightTrigger: number;
  leftStickX: number;
  leftStickY: number;
  rightStickX: number;
  rightStickY: number;
}

export type GfnMouseEvent =
  | { type: 'relativeMove'; dx: number; dy: number }
  | { type: 'button'; index: number; isDown: boolean }
  | { type: 'wheel'; deltaY: number };

export interface XboxVibrationCommand {
  controllerIndex: number;
  leftMotor: number;
  rightMotor: number;
  leftTrigger: number;
  rightTrigger: number;
  durationSeconds: number;
}

export const GFN_GAMEPAD_BUTTON_MAP: ReadonlyArray<readonly [number, number]> = [
  [0, 0x1000],
  [1, 0x2000],
  [2, 0x4000],
  [3, 0x8000],
  [4, 0x0100],
  [5, 0x0200],
  [8, 0x0020],
  [9, 0x0010],
  [10, 0x0040],
  [11, 0x0080],
  [12, 0x0001],
  [13, 0x0002],
  [14, 0x0004],
  [15, 0x0008]
];

export const XBOX_GAMEPAD_BUTTON_MAP: ReadonlyArray<readonly [number, number]> = [
  ...GFN_GAMEPAD_BUTTON_MAP,
  [16, 0x0400]
];

function writeU64BE(view: DataView, byteOffset: number, value: number): void {
  const safe = value > 0 ? Math.trunc(value) : 0;
  const hi = Math.floor(safe / 0x100000000) >>> 0;
  const lo = safe >>> 0;
  view.setUint32(byteOffset, hi, false);
  view.setUint32(byteOffset + 4, lo, false);
}

function writeU64LE(view: DataView, byteOffset: number, value: number): void {
  const safe = value > 0 ? Math.trunc(value) : 0;
  const hi = Math.floor(safe / 0x100000000) >>> 0;
  const lo = safe >>> 0;
  view.setUint32(byteOffset, lo, true);
  view.setUint32(byteOffset + 4, hi, true);
}

function writeSingleEventHeader(view: DataView, timestampUs: number): void {
  view.setUint8(0, 0x22);
  writeU64BE(view, 1, timestampUs);
  view.setUint8(9, 0x21);
}

function scaleAxisI16(v: number): number {
  const clamped = Math.max(-1, Math.min(1, v));
  return Math.trunc(clamped * 32767);
}

function allocView(len: number, out?: Uint8Array<ArrayBuffer>): { bytes: Uint8Array<ArrayBuffer>; view: DataView } {
  const bytes: Uint8Array<ArrayBuffer> =
    out && out.byteLength >= len ? out.subarray(0, len) : new Uint8Array(len);
  if (out && out.byteLength >= len) bytes.fill(0);
  return {
    bytes,
    view: new DataView(bytes.buffer, bytes.byteOffset, len)
  };
}

export function readGamepadButtonMask(
  pad: Gamepad,
  buttonMap: ReadonlyArray<readonly [number, number]>
): number {
  let buttons = 0;
  const btns = pad.buttons;
  for (let i = 0; i < buttonMap.length; i++) {
    const [idx, bit] = buttonMap[i];
    if (btns[idx]?.pressed) buttons |= bit;
  }
  return buttons;
}

export function extractGamepadInput(
  pad: Gamepad,
  buttonMap: ReadonlyArray<readonly [number, number]>
): BinaryGamepadInput {
  return {
    controllerIndex: 0,
    buttons: readGamepadButtonMask(pad, buttonMap),
    leftTrigger: pad.buttons[6]?.value ?? 0,
    rightTrigger: pad.buttons[7]?.value ?? 0,
    leftStickX: pad.axes[0] ?? 0,
    leftStickY: pad.axes[1] ?? 0,
    rightStickX: pad.axes[2] ?? 0,
    rightStickY: pad.axes[3] ?? 0
  };
}

export function encodeGfnGamepad(
  state: BinaryGamepadInput,
  sequence: number,
  protocolVersion: number,
  timestampUs: number,
  out?: Uint8Array<ArrayBuffer>
): Uint8Array<ArrayBuffer> {
  const payloadSize = 38;
  const offset = protocolVersion >= 3 ? 16 : 0;
  const { bytes, view } = allocView(offset + payloadSize, out);

  if (protocolVersion >= 3) {
    view.setUint8(0, 0x23);
    writeU64BE(view, 1, timestampUs);
    view.setUint8(9, 0x26);
    view.setUint8(10, state.controllerIndex & 0xff);
    view.setUint16(11, sequence & 0xffff, false);
    view.setUint8(13, 0x21);
    view.setUint16(14, payloadSize, false);
  }

  view.setUint32(offset, 12, true);
  view.setUint16(offset + 4, 26, true);
  const idx = state.controllerIndex & 3;
  view.setUint16(offset + 6, idx, true);
  const bitmap = (1 << idx) | (1 << (idx + 8));
  view.setUint16(offset + 8, bitmap, true);
  view.setUint16(offset + 10, 20, true);
  view.setUint16(offset + 12, state.buttons & 0xffff, true);
  view.setUint8(offset + 14, Math.trunc(Math.max(0, Math.min(1, state.leftTrigger)) * 255));
  view.setUint8(offset + 15, Math.trunc(Math.max(0, Math.min(1, state.rightTrigger)) * 255));
  view.setInt16(offset + 16, scaleAxisI16(state.leftStickX), true);
  view.setInt16(offset + 18, scaleAxisI16(state.leftStickY), true);
  view.setInt16(offset + 20, scaleAxisI16(state.rightStickX), true);
  view.setInt16(offset + 22, scaleAxisI16(state.rightStickY), true);
  view.setUint8(offset + 26, 0x55);
  writeU64LE(view, offset + 30, timestampUs);
  return bytes;
}

export function encodeGfnMouseMove(
  dx: number,
  dy: number,
  protocolVersion: number,
  timestampUs: number,
  out?: Uint8Array<ArrayBuffer>
): Uint8Array<ArrayBuffer> {
  const payloadSize = 22;
  const offset = protocolVersion >= 3 ? 12 : 0;
  const { bytes, view } = allocView(offset + payloadSize, out);
  if (protocolVersion >= 3) {
    view.setUint8(0, 0x23);
    writeU64BE(view, 1, timestampUs);
    view.setUint8(9, 0x21);
    view.setUint16(10, payloadSize, false);
  }
  view.setUint32(offset, 7, true);
  view.setInt16(offset + 4, Math.max(-32768, Math.min(32767, Math.trunc(dx))), false);
  view.setInt16(offset + 6, Math.max(-32768, Math.min(32767, Math.trunc(dy))), false);
  writeU64LE(view, offset + 14, timestampUs);
  return bytes;
}

export function encodeGfnMouseButton(
  index: number,
  isDown: boolean,
  protocolVersion: number,
  timestampUs: number,
  out?: Uint8Array<ArrayBuffer>
): Uint8Array<ArrayBuffer> {
  const offset = protocolVersion >= 3 ? 10 : 0;
  const { bytes, view } = allocView(offset + 18, out);
  if (protocolVersion >= 3) {
    writeSingleEventHeader(view, timestampUs);
  }
  view.setUint32(offset, isDown ? 8 : 9, true);
  view.setUint8(offset + 4, index & 0xff);
  writeU64LE(view, offset + 10, timestampUs);
  return bytes;
}

export function encodeGfnMouseWheel(
  deltaY: number,
  protocolVersion: number,
  timestampUs: number,
  out?: Uint8Array<ArrayBuffer>
): Uint8Array<ArrayBuffer> {
  const offset = protocolVersion >= 3 ? 10 : 0;
  const { bytes, view } = allocView(offset + 22, out);
  if (protocolVersion >= 3) {
    writeSingleEventHeader(view, timestampUs);
  }
  view.setUint32(offset, 10, true);
  view.setInt16(offset + 6, Math.max(-32768, Math.min(32767, Math.trunc(deltaY))), false);
  writeU64LE(view, offset + 14, timestampUs);
  return bytes;
}

export function encodeGfnMouseEvent(
  event: GfnMouseEvent,
  protocolVersion: number,
  timestampUs: number,
  out?: Uint8Array<ArrayBuffer>
): Uint8Array<ArrayBuffer> {
  switch (event.type) {
    case 'relativeMove':
      return encodeGfnMouseMove(event.dx, event.dy, protocolVersion, timestampUs, out);
    case 'button':
      return encodeGfnMouseButton(event.index, event.isDown, protocolVersion, timestampUs, out);
    case 'wheel':
      return encodeGfnMouseWheel(event.deltaY, protocolVersion, timestampUs, out);
  }
}

const ALPHA_SCANS: readonly number[] = [
  0x1e, 0x30, 0x2e, 0x20, 0x12, 0x21, 0x22, 0x23, 0x17, 0x24, 0x25, 0x26, 0x32,
  0x31, 0x18, 0x19, 0x10, 0x13, 0x1f, 0x14, 0x16, 0x2f, 0x11, 0x2d, 0x15, 0x2c
];

const KEY_MAP_TABLE: Record<number, readonly [number, number]> = {
  0x27: [0x30, 0x0b],
  0x28: [0x0d, 0x1c],
  0x29: [0x1b, 0x01],
  0x2a: [0x08, 0x0e],
  0x2b: [0x09, 0x0f],
  0x2c: [0x20, 0x39],
  0x2d: [0xbd, 0x0c],
  0x2e: [0xbb, 0x0d],
  0x2f: [0xdb, 0x1a],
  0x30: [0xdd, 0x1b],
  0x31: [0xdc, 0x2b],
  0x33: [0xba, 0x27],
  0x34: [0xde, 0x28],
  0x35: [0xc0, 0x29],
  0x36: [0xbc, 0x33],
  0x37: [0xbe, 0x34],
  0x38: [0xbf, 0x35],
  0x39: [0x14, 0x3a],
  0x44: [0x7a, 0x57],
  0x45: [0x7b, 0x58],
  0x49: [0x2d, 0x52],
  0x4a: [0x24, 0x47],
  0x4b: [0x21, 0x49],
  0x4c: [0x2e, 0x53],
  0x4d: [0x23, 0x4f],
  0x4e: [0x22, 0x51],
  0x4f: [0x27, 0x4d],
  0x50: [0x25, 0x4b],
  0x51: [0x28, 0x50],
  0x52: [0x26, 0x48],
  0xe0: [0xa2, 0x1d],
  0xe1: [0xa0, 0x2a],
  0xe2: [0xa4, 0x38],
  0xe3: [0x5b, 0x5b],
  0xe4: [0xa3, 0x1d],
  0xe5: [0xa1, 0x36],
  0xe6: [0xa5, 0x38],
  0xe7: [0x5c, 0x5c]
};

export function windowsKeyMapping(hid: number): readonly [number, number] {
  if (hid >= 0x04 && hid <= 0x1d) {
    return [0x41 + (hid - 0x04), ALPHA_SCANS[hid - 0x04]];
  }
  if (hid >= 0x1e && hid <= 0x26) {
    return [0x31 + (hid - 0x1e), 0x02 + (hid - 0x1e)];
  }
  if (hid >= 0x3a && hid <= 0x43) {
    return [0x70 + (hid - 0x3a), 0x3b + (hid - 0x3a)];
  }
  return KEY_MAP_TABLE[hid] ?? [hid, hid];
}

export function encodeGfnKeyboard(
  keyCode: number,
  isDown: boolean,
  modifiers: number,
  protocolVersion: number,
  timestampUs: number,
  out?: Uint8Array<ArrayBuffer>
): Uint8Array<ArrayBuffer> {
  const offset = protocolVersion >= 3 ? 10 : 0;
  const { bytes, view } = allocView(offset + 18, out);
  if (protocolVersion >= 3) {
    writeSingleEventHeader(view, timestampUs);
  }
  const [vk, scancode] = windowsKeyMapping(keyCode);
  view.setUint32(offset, isDown ? 3 : 4, true);
  view.setUint16(offset + 4, vk & 0xffff, false);
  view.setUint16(offset + 6, modifiers & 0xffff, false);
  view.setUint16(offset + 8, scancode & 0xffff, false);
  writeU64LE(view, offset + 10, timestampUs);
  return bytes;
}

const CHAR_HID_MAP: Record<string, readonly [number, number]> = {
  '0': [39, 0],
  '\n': [40, 0],
  '\r': [40, 0],
  '\t': [43, 0],
  ' ': [44, 0],
  '-': [45, 0],
  '_': [45, 1],
  '=': [46, 0],
  '+': [46, 1],
  '[': [47, 0],
  '{': [47, 1],
  ']': [48, 0],
  '}': [48, 1],
  '\\': [49, 0],
  '|': [49, 1],
  ';': [51, 0],
  ':': [51, 1],
  "'": [52, 0],
  '"': [52, 1],
  '`': [53, 0],
  '~': [53, 1],
  ',': [54, 0],
  '<': [54, 1],
  '.': [55, 0],
  '>': [55, 1],
  '/': [56, 0],
  '?': [56, 1],
  '!': [30, 1],
  '@': [31, 1],
  '#': [32, 1],
  $: [33, 1],
  '%': [34, 1],
  '^': [35, 1],
  '&': [36, 1],
  '*': [37, 1],
  '(': [38, 1],
  ')': [39, 1]
};

function hidMappingForChar(ch: string): readonly [number, number] | null {
  const code = ch.charCodeAt(0);
  if (code >= 97 && code <= 122) return [4 + (code - 97), 0];
  if (code >= 65 && code <= 90) return [4 + (code - 65), 1];
  if (code >= 49 && code <= 57) return [30 + (code - 49), 0];
  return CHAR_HID_MAP[ch] ?? null;
}

export function encodeGfnTextSequence(
  text: string,
  pressEnterBefore: boolean,
  pressEnterAfter: boolean,
  protocolVersion: number,
  startTimestampUs = Math.round(performance.now() * 1000)
): Uint8Array<ArrayBuffer>[] {
  const seq: (readonly [number, number])[] = [];
  if (pressEnterBefore) seq.push([0x28, 0]);
  for (const ch of text) {
    const pair = hidMappingForChar(ch);
    if (pair) seq.push(pair);
  }
  if (pressEnterAfter) seq.push([0x28, 0]);

  const packets: Uint8Array<ArrayBuffer>[] = [];
  for (let i = 0; i < seq.length; i++) {
    const [hid, mods] = seq[i];
    const tDown = startTimestampUs + i * 32_000;
    const tUp = tDown + 16_000;
    packets.push(encodeGfnKeyboard(hid, true, mods, protocolVersion, tDown));
    packets.push(encodeGfnKeyboard(hid, false, mods, protocolVersion, tUp));
  }
  return packets;
}

function mapXboxButtons(mask: number): number {
  let out = 0;
  if ((mask & 0x0400) !== 0) out |= 0x0002;
  if ((mask & 0x0010) !== 0) out |= 0x0004;
  if ((mask & 0x0020) !== 0) out |= 0x0008;
  if ((mask & 0x1000) !== 0) out |= 0x0010;
  if ((mask & 0x2000) !== 0) out |= 0x0020;
  if ((mask & 0x4000) !== 0) out |= 0x0040;
  if ((mask & 0x8000) !== 0) out |= 0x0080;
  if ((mask & 0x0001) !== 0) out |= 0x0100;
  if ((mask & 0x0002) !== 0) out |= 0x0200;
  if ((mask & 0x0004) !== 0) out |= 0x0400;
  if ((mask & 0x0008) !== 0) out |= 0x0800;
  if ((mask & 0x0100) !== 0) out |= 0x1000;
  if ((mask & 0x0200) !== 0) out |= 0x2000;
  if ((mask & 0x0040) !== 0) out |= 0x4000;
  if ((mask & 0x0080) !== 0) out |= 0x8000;
  return out;
}

export function encodeXboxGamepadReport(
  state: BinaryGamepadInput,
  sequence: number,
  timestampMs: number,
  out?: Uint8Array<ArrayBuffer>
): Uint8Array<ArrayBuffer> {
  const { bytes, view } = allocView(38, out);
  view.setUint16(0, 2, true);
  view.setUint32(2, sequence >>> 0, true);
  view.setFloat64(6, timestampMs, true);
  view.setUint8(14, 1);
  view.setUint8(15, state.controllerIndex & 3);
  view.setUint16(16, mapXboxButtons(state.buttons), true);
  view.setInt16(18, scaleAxisI16(state.leftStickX), true);
  view.setInt16(20, scaleAxisI16(state.leftStickY), true);
  view.setInt16(22, scaleAxisI16(state.rightStickX), true);
  view.setInt16(24, scaleAxisI16(state.rightStickY), true);
  view.setUint16(26, Math.trunc(Math.max(0, Math.min(1, state.leftTrigger)) * 65535), true);
  view.setUint16(28, Math.trunc(Math.max(0, Math.min(1, state.rightTrigger)) * 65535), true);
  view.setUint32(30, 0, true);
  view.setUint32(34, 0, true);
  return bytes;
}

export function decodeXboxVibration(data: Uint8Array): XboxVibrationCommand | null {
  if (data.length < 2) return null;
  const flags = data[0] | (data[1] << 8);
  let offset = 2;
  if ((flags & 16) !== 0) offset += 8;
  if ((flags & 128) === 0 || offset + 8 > data.length) return null;
  offset += 1; // subtype
  const controllerIndex = data[offset];
  const leftMotor = Math.min(data[offset + 1], 100) / 100;
  const rightMotor = Math.min(data[offset + 2], 100) / 100;
  const leftTrigger = Math.min(data[offset + 3], 100) / 100;
  const rightTrigger = Math.min(data[offset + 4], 100) / 100;
  const durMs = data[offset + 5] | (data[offset + 6] << 8);
  return {
    controllerIndex,
    leftMotor,
    rightMotor,
    leftTrigger,
    rightTrigger,
    durationSeconds: Math.max(0.05, durMs / 1000)
  };
}

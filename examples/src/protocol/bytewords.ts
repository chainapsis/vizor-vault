/**
 * BCR-2020-012 Bytewords minimal encoding and ISO-HDLC CRC-32 checksum
 * matching `keystone-ur = 0.1.1` / `crc = 3.4.0` in `crates/vault-protocol`.
 */

const BYTEWORDS: readonly string[] = [
  'able', 'acid', 'also', 'apex', 'aqua', 'arch', 'atom', 'aunt',
  'away', 'axis', 'back', 'bald', 'barn', 'belt', 'beta', 'bias',
  'blue', 'body', 'brag', 'brew', 'bulb', 'buzz', 'calm', 'cash',
  'cats', 'chef', 'city', 'claw', 'code', 'cola', 'cook', 'cost',
  'crux', 'curl', 'cusp', 'cyan', 'dark', 'data', 'days', 'deli',
  'dice', 'diet', 'door', 'down', 'draw', 'drop', 'drum', 'dull',
  'duty', 'each', 'easy', 'echo', 'edge', 'epic', 'even', 'exam',
  'exit', 'eyes', 'fact', 'fair', 'fern', 'figs', 'film', 'fish',
  'fizz', 'flap', 'flew', 'flux', 'foxy', 'free', 'frog', 'fuel',
  'fund', 'gala', 'game', 'gear', 'gems', 'gift', 'girl', 'glow',
  'good', 'gray', 'grim', 'guru', 'gush', 'gyro', 'half', 'hang',
  'hard', 'hawk', 'heat', 'help', 'high', 'hill', 'holy', 'hope',
  'horn', 'huts', 'iced', 'idea', 'idle', 'inch', 'inky', 'into',
  'iris', 'iron', 'item', 'jade', 'jazz', 'join', 'jolt', 'jowl',
  'judo', 'jugs', 'jump', 'junk', 'jury', 'keep', 'keno', 'kept',
  'keys', 'kick', 'kiln', 'king', 'kite', 'kiwi', 'knob', 'lamb',
  'lava', 'lazy', 'leaf', 'legs', 'liar', 'limp', 'lion', 'list',
  'logo', 'loud', 'love', 'luau', 'luck', 'lung', 'main', 'many',
  'math', 'maze', 'memo', 'menu', 'meow', 'mild', 'mint', 'miss',
  'monk', 'nail', 'navy', 'need', 'news', 'next', 'noon', 'note',
  'numb', 'obey', 'oboe', 'omit', 'onyx', 'open', 'oval', 'owls',
  'paid', 'part', 'peck', 'play', 'plus', 'poem', 'pool', 'pose',
  'puff', 'puma', 'purr', 'quad', 'quiz', 'race', 'ramp', 'real',
  'redo', 'rich', 'road', 'rock', 'roof', 'ruby', 'ruin', 'runs',
  'rust', 'safe', 'saga', 'scar', 'sets', 'silk', 'skew', 'slot',
  'soap', 'solo', 'song', 'stub', 'surf', 'swan', 'taco', 'task',
  'taxi', 'tent', 'tied', 'time', 'tiny', 'toil', 'tomb', 'toys',
  'trip', 'tuna', 'twin', 'ugly', 'undo', 'unit', 'urge', 'user',
  'vast', 'very', 'veto', 'vial', 'vibe', 'view', 'visa', 'void',
  'vows', 'wall', 'wand', 'warm', 'wasp', 'wave', 'waxy', 'webs',
  'what', 'when', 'whiz', 'wolf', 'work', 'yank', 'yawn', 'yell',
  'yoga', 'yurt', 'zaps', 'zero', 'zest', 'zinc', 'zone', 'zoom',
];

const MINIMAL_ENCODE: readonly string[] = BYTEWORDS.map((w) => w[0] + w[w.length - 1]);
const MINIMAL_DECODE: ReadonlyMap<string, number> = new Map(
  MINIMAL_ENCODE.map((pair, idx) => [pair, idx])
);

const CRC32_TABLE = new Uint32Array(256);
for (let i = 0; i < 256; i++) {
  let c = i;
  for (let k = 0; k < 8; k++) {
    c = (c & 1) !== 0 ? (0xedb88320 ^ (c >>> 1)) >>> 0 : c >>> 1;
  }
  CRC32_TABLE[i] = c;
}

/** ISO-HDLC CRC-32 matching `crc::CRC_32_ISO_HDLC`. */
export function crc32(bytes: Uint8Array): number {
  let crc = 0xffffffff;
  for (let i = 0; i < bytes.length; i++) {
    crc = CRC32_TABLE[(crc ^ bytes[i]) & 0xff] ^ (crc >>> 8);
  }
  return (crc ^ 0xffffffff) >>> 0;
}

export function encodeMinimalBytewords(payload: Uint8Array): string {
  const checksum = crc32(payload);
  let out = '';
  for (let i = 0; i < payload.length; i++) {
    out += MINIMAL_ENCODE[payload[i]];
  }
  out += MINIMAL_ENCODE[(checksum >>> 24) & 0xff];
  out += MINIMAL_ENCODE[(checksum >>> 16) & 0xff];
  out += MINIMAL_ENCODE[(checksum >>> 8) & 0xff];
  out += MINIMAL_ENCODE[checksum & 0xff];
  return out;
}

export function decodeMinimalBytewords(encoded: string): Uint8Array {
  const lower = encoded.toLowerCase();
  if (lower.length < 8 || lower.length % 2 !== 0) {
    throw new Error('Invalid minimal bytewords length');
  }
  const totalBytes = lower.length / 2;
  const buf = new Uint8Array(totalBytes);
  for (let i = 0; i < totalBytes; i++) {
    const pair = lower.slice(i * 2, i * 2 + 2);
    const val = MINIMAL_DECODE.get(pair);
    if (val === undefined) {
      throw new Error(`Invalid bytewords token: ${pair}`);
    }
    buf[i] = val;
  }
  const payload = buf.subarray(0, totalBytes - 4);
  const expected = new DataView(buf.buffer, buf.byteOffset + totalBytes - 4, 4).getUint32(0, false);
  const actual = crc32(payload);
  if (actual !== expected) {
    throw new Error('Bytewords CRC-32 checksum mismatch');
  }
  return payload.slice();
}

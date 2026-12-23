import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import QRCode from 'qrcode';
import { prepareZXingModule } from 'zxing-wasm/reader';
import { beforeAll, describe, expect, it } from 'vitest';
import { decodeQr } from '../src/qr/decoder';

const FRAME = { width: 1920, height: 1080 };

/**
 * Draws a level M QR on a light plate over a dark room, off centre, with camera
 * noise. `scale` is camera pixels per module; edges are area averaged.
 */
function cameraFrame(bytes: Uint8Array, scale: number, left: number, top: number): ImageData {
  const { size, data: modules } = QRCode.create([{ data: bytes, mode: 'byte' }], {
    errorCorrectionLevel: 'M',
  }).modules;
  const quiet = 4;
  const samples = 4;
  let seed = 1;
  const data = new Uint8ClampedArray(FRAME.width * FRAME.height * 4);
  for (let y = 0; y < FRAME.height; y++) {
    for (let x = 0; x < FRAME.width; x++) {
      let sum = 0;
      for (let i = 0; i < samples * samples; i++) {
        const col = Math.floor((x + ((i % samples) + 0.5) / samples - left) / scale) - quiet;
        const row = Math.floor((y + (Math.floor(i / samples) + 0.5) / samples - top) / scale) - quiet;
        const onPlate = Math.min(col, row) >= -quiet && Math.max(col, row) < size + quiet;
        const onCode = Math.min(col, row) >= 0 && Math.max(col, row) < size;
        sum += !onPlate ? 60 : onCode && modules[row * size + col] ? 25 : 225;
      }
      seed = (Math.imul(seed, 1103515245) + 12345) >>> 0;
      const noise = ((seed >>> 16) % 41) - 20;
      data.fill(sum / (samples * samples) + noise, (y * FRAME.width + x) * 4, (y * FRAME.width + x) * 4 + 3);
      data[(y * FRAME.width + x) * 4 + 3] = 255;
    }
  }
  return { ...FRAME, data, colorSpace: 'srgb' } as ImageData;
}

describe('decodeQr', () => {
  beforeAll(async () => {
    const wasm = createRequire(import.meta.url).resolve('zxing-wasm/reader/zxing_reader.wasm');
    await prepareZXingModule({
      overrides: { wasmBinary: Uint8Array.from(readFileSync(wasm)).buffer },
      fireImmediately: true,
    });
  });

  // Account QRs have 69 modules a side and the densest response 113.
  it.each([
    ['account', 320, 1450],
    ['response', 890, 20],
  ])('reads a small, noisy %s QR outside the square preview', async (_name, length, left) => {
    const payload = Uint8Array.from({ length }, (_, i) => (i * 151 + 128) & 0xff);
    expect(await decodeQr(cameraFrame(payload, 3.3, left, 40))).toEqual(payload);
  });

  it('returns null when no QR is in view', async () => {
    const blank = new Uint8ClampedArray(FRAME.width * FRAME.height * 4).fill(128);
    expect(await decodeQr({ ...FRAME, data: blank, colorSpace: 'srgb' } as ImageData)).toBeNull();
  });
});

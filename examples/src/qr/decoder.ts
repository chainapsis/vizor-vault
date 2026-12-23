/// <reference types="vite/client" />
/**
 * Binary QR decoding with ZXing-C++, the same engine as the Vault Android app.
 * The WASM is bundled with the demo: zxing-wasm would otherwise fetch it from a CDN.
 */

import { prepareZXingModule, readBarcodes, type ReaderOptions } from 'zxing-wasm/reader';
import readerWasmUrl from 'zxing-wasm/reader/zxing_reader.wasm?url';

// One shared object: zxing-wasm loads the module again when the overrides differ.
const MODULE_OVERRIDES = { locateFile: () => readerWasmUrl };

const READER_OPTIONS: ReaderOptions = {
  formats: ['QRCode'],
  tryHarder: true,
  // Vault always draws dark modules on a light plate.
  tryInvert: false,
  maxNumberOfSymbols: 1,
};

/** Loads the bundled decoder. Safe to call for every camera start. */
export async function loadQrDecoder(): Promise<void> {
  try {
    await prepareZXingModule({ overrides: MODULE_OVERRIDES, fireImmediately: true });
  } catch {
    throw new Error('QR reader failed to load. Reload the page and try again.');
  }
}

/** Returns the exact payload bytes of a QR anywhere in the image, or null. */
export async function decodeQr(image: ImageData): Promise<Uint8Array | null> {
  const [symbol] = await readBarcodes(image, READER_OPTIONS);
  return symbol?.isValid && symbol.bytes.length > 0 ? symbol.bytes : null;
}

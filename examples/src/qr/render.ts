/**
 * High-contrast crisp SVG QR code renderer using ISO/IEC 18004 `qrcode`.
 * Supports both raw binary Byte-mode frames (`Uint8Array`) and ASCII strings (addresses).
 */

import QRCode from 'qrcode';

export function renderQrToSvg(svgEl: SVGSVGElement, payload: string | Uint8Array): void {
  const qr =
    typeof payload === 'string'
      ? QRCode.create(payload, { errorCorrectionLevel: 'L' })
      : QRCode.create([{ data: payload, mode: 'byte' }], { errorCorrectionLevel: 'L' });
  const size = qr.modules.size;
  const data = qr.modules.data;
  const quiet = 2;
  const total = size + quiet * 2;

  let path = '';
  for (let r = 0; r < size; r++) {
    for (let c = 0; c < size; c++) {
      if (data[r * size + c]) {
        path += `M${c + quiet},${r + quiet}h1v1h-1z`;
      }
    }
  }

  svgEl.setAttribute('viewBox', `0 0 ${total} ${total}`);
  svgEl.innerHTML = `<rect width="${total}" height="${total}" fill="#FFFFFF"/><path d="${path}" fill="#181818"/>`;
}

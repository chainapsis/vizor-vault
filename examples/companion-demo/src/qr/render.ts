/**
 * High-contrast crisp SVG QR code renderer using ISO/IEC 18004 `qrcode`.
 */

import QRCode from 'qrcode';

export function renderQrToSvg(svgEl: SVGSVGElement, payload: string): void {
  const qr = QRCode.create(payload, { errorCorrectionLevel: 'L' });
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

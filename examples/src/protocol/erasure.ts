/**
 * Systematic Cauchy Reed-Solomon erasure coding over GF(2^16).
 * Matches `crates/vizor-vault-protocol/src/erasure.rs` bit-for-bit.
 */

// GF(2^16), primitive polynomial x^16 + x^12 + x^3 + x + 1 (0x100b).
function mul(a: number, b: number): number {
  let result = 0;
  let x = a & 0xffff;
  let y = b & 0xffff;
  for (let i = 0; i < 16; i++) {
    if ((y & 1) !== 0) {
      result ^= x;
    }
    const msb = (x & 0x8000) !== 0;
    x = ((x << 1) & 0xffff) ^ (msb ? 0x100b : 0);
    y >>>= 1;
  }
  return result & 0xffff;
}

function inverse(a: number): number {
  if (a === 0) throw new Error('GF(2^16) division by zero');
  let r = a & 0xffff;
  for (let i = 0; i < 14; i++) {
    r = mul(mul(r, r), a);
  }
  return mul(r, r);
}

function coefficient(row: number, column: number): number {
  return inverse(row ^ column);
}

function accumulate(dst: Uint8Array, src: Uint8Array, factor: number): void {
  for (let i = 0; i + 1 < dst.length; i += 2) {
    const word = src[i] | (src[i + 1] << 8);
    const prod = mul(word, factor);
    dst[i] ^= prod & 0xff;
    dst[i + 1] ^= (prod >>> 8) & 0xff;
  }
}

export function parity(data: Uint8Array, index: number, out: Uint8Array): void {
  const size = out.length;
  const k = Math.floor(data.length / size);
  for (let col = 0; col < k; col++) {
    const source = data.subarray(col * size, (col + 1) * size);
    accumulate(out, source, coefficient(index, col));
  }
}

export function restore(rows: Map<number, Uint8Array>, k: number, size: number): Uint8Array {
  const data = new Uint8Array(k * size);
  const missing: number[] = [];
  for (let i = 0; i < k; i++) {
    const row = rows.get(i);
    if (row) {
      data.set(row, i * size);
    } else {
      missing.push(i);
    }
  }
  const m = missing.length;
  if (m === 0) {
    return data;
  }

  const sortedIndices = Array.from(rows.keys()).sort((a, b) => a - b);
  const repairIndices = sortedIndices.filter((i) => i >= k).slice(0, m);
  const presentSources = sortedIndices.filter((i) => i < k);
  if (repairIndices.length !== m) {
    throw new Error('Insufficient parity shards for recovery');
  }

  const matrix: number[][] = [];
  const rhs: Uint8Array[] = [];
  for (const i of repairIndices) {
    const repair = rows.get(i)!;
    const residual = repair.slice();
    for (const j of presentSources) {
      accumulate(residual, rows.get(j)!, coefficient(i, j));
    }
    matrix.push(missing.map((j) => coefficient(i, j)));
    rhs.push(residual);
  }

  for (let p = 0; p < m; p++) {
    const pivot = matrix[p];
    if (pivot[p] === 0) {
      throw new Error('Singular erasure matrix');
    }
    const scale = inverse(pivot[p]);
    for (let r = p + 1; r < m; r++) {
      const factor = mul(matrix[r][p], scale);
      for (let c = p + 1; c < m; c++) {
        matrix[r][c] ^= mul(pivot[c], factor);
      }
      accumulate(rhs[r], rhs[p], factor);
    }
  }

  for (let p = m - 1; p >= 0; p--) {
    for (let j = p + 1; j < m; j++) {
      const offset = missing[j] * size;
      accumulate(rhs[p], data.subarray(offset, offset + size), matrix[p][j]);
    }
    const offset = missing[p] * size;
    accumulate(data.subarray(offset, offset + size), rhs[p], inverse(matrix[p][p]));
  }

  return data;
}

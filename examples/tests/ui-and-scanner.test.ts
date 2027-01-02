import { readFileSync } from 'node:fs';
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest';
import {
  chooseSelectedCameraId,
  mountCompanionApp,
  resolveCommittedCameraId,
} from '../src/main';
import { ProtoWriter } from '../src/protocol/protobuf';
import {
  MessageKind,
  PoolId,
  QrFrameEncoder,
  bytesToHex,
  decodeAccountExportProtobuf,
  encodeSigningRoundResponseProtobuf,
  hexToBytes,
} from '../src/protocol/protocol';
import { buildSimulatedResponse, SAMPLE_TESTNET_ACCOUNT_FRAME_HEX } from '../src/protocol/sample';
import { CameraDevice, QrScannerCallbacks, WebcamQrScanner } from '../src/qr/scanner';
import { decodeQr, loadQrDecoder } from '../src/qr/decoder';
import { initWasmEngine } from '../src/wasm/engine';

vi.mock('../src/qr/decoder', () => ({
  loadQrDecoder: vi.fn(async () => {}),
  decodeQr: vi.fn(async () => null),
}));

// ── Minimal Deterministic Fake DOM & Browser Media Mocks ─────────────────────
class FakeClassList {
  private set = new Set<string>();
  constructor(initial: string[] = []) {
    for (const c of initial) if (c) this.set.add(c);
  }
  add(...tokens: string[]): void {
    for (const t of tokens) this.set.add(t);
  }
  remove(...tokens: string[]): void {
    for (const t of tokens) this.set.delete(t);
  }
  toggle(token: string, force?: boolean): boolean {
    const next = force ?? !this.set.has(token);
    if (next) this.set.add(token);
    else this.set.delete(token);
    return next;
  }
  contains(token: string): boolean {
    return this.set.has(token);
  }
}

class FakeElement {
  id = '';
  tagName: string;
  textContent = '';
  private _innerHTML = '';
  hidden = false;
  disabled = false;
  value = '';
  selected = false;
  muted = false;
  srcObject: unknown = null;
  readyState = 4;
  videoWidth = 0;
  videoHeight = 0;
  dataset: Record<string, string> = {};
  classList: FakeClassList;
  children: FakeElement[] = [];
  private attrs = new Map<string, string>();
  private listeners = new Map<string, Set<(ev: { preventDefault: () => void }) => void>>();

  constructor(tagName: string, id = '', classes: string[] = []) {
    this.tagName = tagName.toUpperCase();
    this.id = id;
    this.classList = new FakeClassList(classes);
  }

  get innerHTML(): string {
    return this._innerHTML;
  }
  set innerHTML(val: string) {
    this._innerHTML = val;
    if (val === '') {
      this.children = [];
      if (this.tagName === 'SELECT') {
        this.value = '';
      }
    }
  }

  setAttribute(name: string, val: string): void {
    this.attrs.set(name, val);
  }
  getAttribute(name: string): string | null {
    return this.attrs.get(name) ?? null;
  }
  removeAttribute(name: string): void {
    this.attrs.delete(name);
  }
  appendChild(child: FakeElement): FakeElement {
    this.children.push(child);
    if (this.tagName === 'SELECT') {
      if (child.selected) {
        for (const c of this.children) {
          if (c !== child) c.selected = false;
        }
        this.value = child.value;
      } else if (this.children.length === 1) {
        child.selected = true;
        this.value = child.value;
      }
    }
    return child;
  }
  addEventListener(type: string, fn: (ev: { preventDefault: () => void }) => void): void {
    let set = this.listeners.get(type);
    if (!set) {
      set = new Set();
      this.listeners.set(type, set);
    }
    set.add(fn);
  }
  removeEventListener(type: string, fn: (ev: { preventDefault: () => void }) => void): void {
    this.listeners.get(type)?.delete(fn);
  }
  dispatch(type: string): void {
    for (const fn of this.listeners.get(type) ?? []) {
      fn({ preventDefault: () => {} });
    }
  }
  click(): void {
    if (this.disabled) return;
    this.dispatch('click');
  }
  async play(): Promise<void> {}
}

function createFakeCompanionDocument() {
  const byId = new Map<string, FakeElement>();
  const stepBtns: FakeElement[] = [];
  const pillBtns: FakeElement[] = [];
  const densityBtns: FakeElement[] = [];

  const reg = (tag: string, id: string, classes: string[] = []): FakeElement => {
    const el = new FakeElement(tag, id, classes);
    byId.set(id, el);
    return el;
  };

  reg('a', 'brandLink');
  for (const s of [1, 2, 3]) {
    const btn = new FakeElement('button', `stepBtn${s}`, ['step-btn']);
    btn.dataset.step = String(s);
    if (s > 1) {
      btn.disabled = true;
      btn.classList.add('is-locked');
    }
    stepBtns.push(btn);
    byId.set(btn.id, btn);
    reg('section', `stage-${s}`, ['stage']);
  }

  // Step 1
  reg('div', 'accountGuide');
  reg('div', 'postQuantumGuide');
  reg('button', 'cancelPostQuantum');
  reg('video', 'connectVideo');
  reg('span', 'connectDot');
  reg('span', 'connectStatus');
  const connectCamWrap = reg('div', 'connectCameraWrap');
  connectCamWrap.hidden = true;
  reg('select', 'connectCameraSelect');
  const connectProg = reg('div', 'connectProgress');
  connectProg.hidden = true;
  const connectErr = reg('p', 'connectError');
  connectErr.hidden = true;

  // Step 2
  reg('span', 'connectedAccountMeta');
  reg('button', 'switchAccountBtn');
  for (const sc of [
    'shielded', 'postQuantum', 'verify-addr', 'wrong-net',
    'key-upgrade', 'nu9-shielded', 'hybrid-send', 'verify-hybrid',
  ]) {
    const p = new FakeElement('button', `pill-${sc}`, [
      'pill-btn',
      ...(sc === 'shielded' ? ['is-active'] : []),
    ]);
    p.dataset.scenario = sc;
    pillBtns.push(p);
    byId.set(p.id, p);
  }
  reg('p', 'stepInstruction');
  const guardCard = reg('div', 'stageGuardCard');
  guardCard.hidden = true;
  reg('h2', 'guardTitle');
  reg('p', 'guardBody');
  reg('button', 'guardSwitchBtn');
  reg('button', 'guardBackBtn');
  reg('div', 'qrPlate');
  reg('svg', 'requestQr');
  reg('div', 'qrReadout');
  reg('div', 'qrControls');
  reg('div', 'addressPanel').hidden = true;
  reg('textarea', 'addressText');
  reg('button', 'qrZoomBtn');
  reg('button', 'copyAddressBtn');
  reg('button', 'editDisclosureBtn');
  reg('span', 'editDisclosureLabel');
  reg('div', 'inlineEditor');
  reg('div', 'memoField');
  reg('p', 'memoNote').hidden = true;
  const amount = reg('input', 'amountInput');
  amount.value = '0.25';
  const memo = reg('input', 'memoInput');
  memo.value = 'Vizor Vault demo';
  const reqErr = reg('p', 'requestError');
  reqErr.hidden = true;
  for (const d of ['low', 'med', 'high']) {
    const b = new FakeElement('button', `density-${d}`, [
      'density-btn',
      ...(d === 'med' ? ['is-active'] : []),
    ]);
    b.dataset.density = d;
    densityBtns.push(b);
    byId.set(b.id, b);
  }
  reg('button', 'scanResponseBtn');

  // Step 3
  reg('div', 'verifyScanSubstage');
  const verifyResult = reg('div', 'verifyResultSubstage');
  verifyResult.hidden = true;
  reg('span', 'verifyContextMeta');
  reg('button', 'backToRequestBtn');
  reg('video', 'verifyVideo');
  reg('span', 'verifyDot');
  reg('span', 'verifyStatus');
  const verifyCamWrap = reg('div', 'verifyCameraWrap');
  verifyCamWrap.hidden = true;
  reg('select', 'verifyCameraSelect');
  const verifyProg = reg('div', 'verifyProgress');
  verifyProg.hidden = true;
  const verifyErr = reg('p', 'verifyScanError');
  verifyErr.hidden = true;
  reg('div', 'resultEmblem');
  reg('svg', 'resultIcon');
  reg('h1', 'resultTitle');
  reg('p', 'resultSubtitle');
  reg('p', 'resultFootnote');
  reg('dd', 'kvBinding');
  reg('dt', 'kvDigestLabel');
  reg('dd', 'kvDigest');
  reg('dd', 'kvAccount');
  reg('button', 'tryAnotherBtn');

  const doc = {
    getElementById(id: string) {
      return byId.get(id) ?? null;
    },
    querySelectorAll(selector: string) {
      if (selector === '.step-btn') return stepBtns;
      if (selector === '.pill-btn') return pillBtns;
      if (selector === '.density-btn') return densityBtns;
      return [];
    },
    createElement(tag: string) {
      return new FakeElement(tag);
    },
  } as unknown as Document;

  return { doc, byId, stepBtns, pillBtns, densityBtns };
}

function createNoopScannerFactory() {
  const scanners: Array<{ startCalls: Array<string | null | undefined>; stopCalls: number }> = [];
  const createScanner = (_el: HTMLVideoElement, _cb: QrScannerCallbacks) => {
    const rec = { startCalls: [] as Array<string | null | undefined>, stopCalls: 0 };
    scanners.push(rec);
    return {
      async start(deviceId?: string | null) {
        rec.startCalls.push(deviceId);
      },
      stop() {
        rec.stopCalls += 1;
      },
    } as unknown as WebcamQrScanner;
  };
  return { createScanner, scanners };
}

describe('Companion UI verification truthfulness, PQ guard, amount validation & stale cache (G-EX-PQBIND / G-EX-VERIFIED / B11-R19-05 / B11-R20-01 / B11-R20-04)', () => {
  beforeAll(async () => {
    await initWasmEngine();
  });

  it('requires a scanned account and an available request engine', () => {
    const { createScanner } = createNoopScannerFactory();
    const app = mountCompanionApp({
      doc: createFakeCompanionDocument().doc,
      wasmReadyOverride: () => false,
      renderQr: () => {},
      createScanner,
    });
    expect(app.getStep()).toBe(1);
    expect(app.getConnectedAccount()).toBeNull();
    expect(app.canEnterStep(3)).toBe(false);
    app.connectCallbacks.onFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    expect(app.getActiveRequest()).toBeNull();
    expect(app.canEnterStep(3)).toBe(false);
    app.destroy();
  });

  it('keeps binding-only verification distinct from signature verification', () => {
    const { createScanner } = createNoopScannerFactory();
    let ready = true;
    const domFallback = createFakeCompanionDocument();
    const appFallback = mountCompanionApp({
      doc: domFallback.doc,
      wasmReadyOverride: () => ready,
      renderQr: () => {},
      createScanner,
    });
    appFallback.connectCallbacks.onFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    ready = false;
    const req = appFallback.getActiveRequest()!;
    expect(req).not.toBeNull();
    domFallback.byId.get('scanResponseBtn')!.click();

    const forgedResp = buildSimulatedResponse(req, PoolId.Orchard);
    forgedResp.children[0][0].signature.fill(0x00); // all-zero forged signature bytes
    const forgedEnc = new QrFrameEncoder(
      MessageKind.RoundResponse,
      encodeSigningRoundResponseProtobuf(forgedResp),
      600
    );
    for (let seq = 1; seq <= forgedEnc.fragmentCount; seq++) {
      appFallback.verifyCallbacks.onFrame(forgedEnc.frameWithSequence(seq));
    }
    expect(domFallback.byId.get('resultTitle')!.textContent).toBe(
      'Binding matched — cryptographic verifier unavailable'
    );
    expect(domFallback.byId.get('resultTitle')!.textContent).not.toBe('Signature verified');
    expect(domFallback.byId.get('resultEmblem')!.classList.contains('is-unverified')).toBe(true);
    appFallback.destroy();

    // 4. Real WASM cryptographic verification on signed fixture -> "Signature verified"
    const vector = JSON.parse(
      readFileSync(new URL('./fixtures/testnet-quantum.json', import.meta.url), 'utf8')
    );
    const domReal = createFakeCompanionDocument();
    const appReal = mountCompanionApp({
      doc: domReal.doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner,
    });
    const acctEnc = new QrFrameEncoder(MessageKind.Account, hexToBytes(vector.account), 1536, 1);
    appReal.connectCallbacks.onFrame(acctEnc.frameWithSequence(1));
    expect(appReal.getStep()).toBe(2);
    expect(domReal.byId.get('connectedAccountMeta')!.innerHTML).toContain('Post-quantum');

    // Note fixture was built for 0.25 ZEC with empty memo under the post-quantum scenario:
    appReal.selectScenario('postQuantum');
    domReal.byId.get('amountInput')!.value = '0.25';
    domReal.byId.get('memoInput')!.value = '';
    domReal.byId.get('amountInput')!.dispatch('input');
    domReal.byId.get('scanResponseBtn')!.click();
    for (const frameHex of vector.resp as string[]) {
      appReal.verifyCallbacks.onFrame(hexToBytes(frameHex));
    }
    expect(domReal.byId.get('resultTitle')!.textContent).toBe('Signature verified');
    expect(domReal.byId.get('resultSubtitle')!.textContent).toBe(
      'Cryptographic proof matched the exact PCZT request.'
    );
    expect(domReal.byId.get('resultEmblem')!.classList.contains('is-unverified')).toBe(false);
    expect(domReal.byId.get('resultEmblem')!.classList.contains('is-error')).toBe(false);
    appReal.destroy();
  });

  it('adds verified post-quantum keys only for the connected account and supports cancellation', () => {
    const dom = createFakeCompanionDocument();
    const app = mountCompanionApp({
      doc: dom.doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner: createNoopScannerFactory().createScanner,
    });
    const scan = (data: Uint8Array) => app.connectCallbacks.onFrame(
      new QrFrameEncoder(MessageKind.Account, data, 1536, 1).frameWithSequence(1)
    );
    const account = hexToBytes(JSON.parse(
      readFileSync(new URL('./fixtures/testnet-quantum.json', import.meta.url), 'utf8')
    ).account);
    const full = decodeAccountExportProtobuf(account);
    const shielded = new ProtoWriter()
      .uint32(2, full.network)
      .bytes(4, full.seedFingerprint)
      .string(5, full.canonicalUfvk)
      .bytes(6, full.accountCommitment)
      .finish();
    scan(shielded);
    const original = app.getConnectedAccount();
    app.selectScenario('postQuantum');
    expect(app.getActiveRequest()).toBeNull();
    dom.byId.get('guardSwitchBtn')!.click();
    expect(app.getStep()).toBe(1);
    expect(dom.byId.get('postQuantumGuide')!.hidden).toBe(false);
    scan(shielded);
    expect(dom.byId.get('connectError')!.textContent).toContain('Turn on Post-quantum transparent');
    const other = JSON.parse(
      readFileSync(new URL('./fixtures/mainnet-ironwood.json', import.meta.url), 'utf8')
    );
    scan(hexToBytes(other.account));
    expect(dom.byId.get('connectError')!.textContent).toContain('Different account');
    expect(app.getConnectedAccount()).toBe(original);
    expect(app.canEnterStep(3)).toBe(false);
    dom.byId.get('cancelPostQuantum')!.click();
    expect(app.getScenario()).toBe('shielded');
    expect(app.getConnectedAccount()).toBe(original);
    expect(app.getActiveRequest()).not.toBeNull();
    app.selectScenario('postQuantum');
    dom.byId.get('guardSwitchBtn')!.click();
    scan(account);
    expect(app.getScenario()).toBe('postQuantum');
    expect(app.getStep()).toBe(2);
    expect(app.getConnectedAccount()?.pqKeys?.bindingVerified).toBe(true);
    expect(app.canEnterStep(3)).toBe(true);
    expect(dom.byId.get('postQuantumGuide')!.hidden).toBe(true);
    app.destroy();
  });

  it('rejects forged PQ account QR at Step 1 and blocks post-quantum UI when bindingVerified !== true', () => {
    const vector = JSON.parse(
      readFileSync(new URL('./fixtures/testnet-quantum.json', import.meta.url), 'utf8')
    );
    const validAccount = decodeAccountExportProtobuf(hexToBytes(vector.account));

    const dom = createFakeCompanionDocument();
    const { createScanner } = createNoopScannerFactory();
    const app = mountCompanionApp({
      doc: dom.doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner,
    });

    // Feed a forged PQ signature Account QR frame at Step 1 -> stays on Step 1 with visible error.
    const rawPq = new ProtoWriter()
      .uint32(1, 1)
      .bytes(4, validAccount.pqKeys!.publicKeys[0])
      .finish();
    const forgedSig = validAccount.pqKeys!.bindingSignature.slice();
    forgedSig[10] ^= 0xff;
    const forgedProtobuf = new ProtoWriter()
      .uint32(2, validAccount.network)
      .bytes(4, validAccount.seedFingerprint)
      .string(5, validAccount.canonicalUfvk)
      .bytes(6, validAccount.accountCommitment)
      .bytes(23, rawPq)
      .bytes(24, forgedSig)
      .finish();
    const forgedFrame = new QrFrameEncoder(
      MessageKind.Account,
      forgedProtobuf,
      1536,
      1
    ).frameWithSequence(1);
    app.connectCallbacks.onFrame(forgedFrame);

    expect(app.getStep()).toBe(1);
    expect(app.getConnectedAccount()).toBeNull();
    expect(dom.byId.get('connectError')!.hidden).toBe(false);
    expect(dom.byId.get('connectError')!.textContent).toMatch(/post-quantum key binding/);

    // Defense-in-depth: an in-memory account with bindingVerified: false or null is blocked from post-quantum.
    app.setConnectedAccountForTest({
      ...validAccount,
      pqKeys: { ...validAccount.pqKeys!, bindingVerified: false },
    });
    expect(dom.byId.get('connectedAccountMeta')!.innerHTML).toContain('PQ unverified');
    app.selectScenario('postQuantum');
    expect(dom.byId.get('stageGuardCard')!.hidden).toBe(false);
    expect(dom.byId.get('guardTitle')!.textContent).toBe('Unverified post-quantum key');
    expect(app.getActiveRequest()).toBeNull();
    expect(app.canEnterStep(3)).toBe(false);
    app.destroy();
  });

  it('surfaces a visible validation error and disables Step 3 on invalid/zero/negative/overflow amounts', () => {
    const dom = createFakeCompanionDocument();
    const { createScanner } = createNoopScannerFactory();
    const app = mountCompanionApp({
      doc: dom.doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner,
    });
    app.connectCallbacks.onFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    expect(app.getActiveRequest()).not.toBeNull();
    expect(app.canEnterStep(3)).toBe(true);

    for (const invalid of ['', '0', '-1', 'abc', '184467440738']) {
      dom.byId.get('amountInput')!.value = invalid;
      dom.byId.get('amountInput')!.dispatch('input');

      expect(app.getActiveRequest()).toBeNull();
      expect(app.canEnterStep(3)).toBe(false);
      expect(dom.byId.get('qrPlate')!.hidden).toBe(true);
      expect(dom.byId.get('qrControls')!.hidden).toBe(true);
      expect(dom.byId.get('editDisclosureBtn')!.hidden).toBe(false);
      expect(dom.byId.get('scanResponseBtn')!.hidden).toBe(true);
      expect(dom.byId.get('requestError')!.hidden).toBe(false);
      expect(dom.byId.get('requestError')!.textContent.length).toBeGreaterThan(0);
      expect(dom.byId.get('amountInput')!.getAttribute('aria-invalid')).toBe('true');
      expect(dom.byId.get('inlineEditor')!.classList.contains('is-open')).toBe(true);
    }

    // Recovering to a valid amount clears the error and restores request building.
    dom.byId.get('amountInput')!.value = '1.25';
    dom.byId.get('amountInput')!.dispatch('input');
    expect(dom.byId.get('requestError')!.hidden).toBe(true);
    expect(dom.byId.get('amountInput')!.getAttribute('aria-invalid')).toBeNull();
    expect(app.getActiveRequest()).not.toBeNull();
    expect(dom.byId.get('qrReadout')!.innerHTML).toContain('1.25 ZEC');
    expect(dom.byId.get('qrReadout')!.innerHTML).toContain('class="qr-frame"');
    expect(dom.byId.get('qrControls')!.hidden).toBe(false);
    expect(app.canEnterStep(3)).toBe(true);
    app.destroy();
  });

  it('keeps the separate editor and density controls in sync when switching scenarios', () => {
    const { doc, byId, pillBtns } = createFakeCompanionDocument();
    const app = mountCompanionApp({
      doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner: createNoopScannerFactory().createScanner,
    });
    const edit = byId.get('editDisclosureBtn')!;
    const editor = byId.get('inlineEditor')!;
    const density = byId.get('qrControls')!;
    const scan = byId.get('scanResponseBtn')!;
    app.connectCallbacks.onFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    for (const scenario of ['postQuantum', 'verify-addr']) {
      edit.click();
      expect(editor.classList.contains('is-open')).toBe(true);
      pillBtns.find((btn) => btn.dataset.scenario === scenario)!.click();
      expect(edit.hidden).toBe(true);
      expect(edit.getAttribute('aria-expanded')).toBe('false');
      expect(editor.classList.contains('is-open')).toBe(false);
      expect(density.hidden).toBe(true);
      expect(scan.hidden).toBe(true);
      expect(byId.get('stageGuardCard')!.hidden).toBe(scenario !== 'postQuantum');
      expect(byId.get('qrPlate')!.hidden).toBe(scenario === 'postQuantum');

      app.selectScenario('wrong-net');
      expect(edit.hidden).toBe(false);
      expect(density.hidden).toBe(false);
      expect(scan.hidden).toBe(true);
      app.selectScenario('shielded');
      expect(scan.hidden).toBe(false);
    }
    app.destroy();
  });

  it('offers no memo for post-quantum and keeps the shielded memo across scenario switches', () => {
    const { doc, byId } = createFakeCompanionDocument();
    const app = mountCompanionApp({
      doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner: createNoopScannerFactory().createScanner,
    });
    const account = JSON.parse(
      readFileSync(new URL('./fixtures/testnet-quantum.json', import.meta.url), 'utf8')
    ).account;
    app.connectCallbacks.onFrame(
      new QrFrameEncoder(MessageKind.Account, hexToBytes(account), 1536, 1).frameWithSequence(1)
    );
    const memo = byId.get('memoInput')!;
    const setMemo = (value: string) => {
      memo.value = value;
      memo.dispatch('input');
    };
    const digest = () => bytesToHex(app.getActiveRequest()!.roundDigest);
    // Shielded PCZTs carry fresh randomness. Their operation ID covers the memo.
    const operation = () => bytesToHex(app.getActiveRequest()!.operationId);
    const expectMemoOffered = (offered: boolean) => {
      expect(byId.get('memoField')!.hidden).toBe(!offered);
      expect(byId.get('memoNote')!.hidden).toBe(offered);
      expect(byId.get('editDisclosureLabel')!.textContent).toBe(
        offered ? 'Edit amount / memo' : 'Edit amount'
      );
    };

    const defaultMemo = operation();
    setMemo('Rent');
    const rent = operation();
    expect(rent).not.toBe(defaultMemo);

    app.selectScenario('postQuantum');
    expectMemoOffered(false);
    expect(byId.get('editDisclosureBtn')!.hidden).toBe(false);
    const postQuantumDigest = digest();
    setMemo('Never part of this request');
    expect(digest()).toBe(postQuantumDigest);
    setMemo('Rent');

    for (const scenario of ['wrong-net', 'shielded'] as const) {
      app.selectScenario(scenario);
      expectMemoOffered(true);
      expect(memo.value).toBe('Rent');
    }
    expect(operation()).toBe(rent);
    app.destroy();
  });

  it('names the real pool and the controls Vault shows', () => {
    const { doc, byId } = createFakeCompanionDocument();
    const app = mountCompanionApp({
      doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner: createNoopScannerFactory().createScanner,
    });
    app.connectCallbacks.onFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    const instruction = byId.get('stepInstruction')!;
    expect(byId.get('qrReadout')!.innerHTML).toContain('Ironwood');
    expect(instruction.innerHTML).toContain('<strong>Scan request</strong>');
    app.setStep(3);
    expect(byId.get('verifyContextMeta')!.innerHTML).toContain('Ironwood');
    app.setStep(2);
    app.selectScenario('wrong-net');
    expect(instruction.innerHTML).toContain('<strong>Scan request</strong>');
    app.selectScenario('verify-addr');
    expect(instruction.innerHTML).toContain('<strong>My address</strong>');
    expect(instruction.innerHTML).toContain('scan icon at the top right');
    app.destroy();
    const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
    expect(html).not.toContain('Orchard');
  });

  it('loads no fonts or scripts from another origin', () => {
    const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
    const css = readFileSync(new URL('../src/style.css', import.meta.url), 'utf8');
    expect(html).not.toMatch(/(?:src|href)="(?:https?:)?\/\//);
    expect(css).not.toMatch(/@import|url\(\s*['"]?(?:https?:)?\/\//);
  });

  it('invalidates cached lastVerification on Step 2 return, scenario switches, and request edits (B11-R20-01)', () => {
    const dom = createFakeCompanionDocument();
    const { createScanner } = createNoopScannerFactory();
    const app = mountCompanionApp({
      doc: dom.doc,
      wasmReadyOverride: () => true,
      renderQr: () => {},
      createScanner,
    });
    app.connectCallbacks.onFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    dom.byId.get('scanResponseBtn')!.click();
    const response = buildSimulatedResponse(app.getActiveRequest()!, PoolId.Orchard);
    const frames = new QrFrameEncoder(
      MessageKind.RoundResponse,
      encodeSigningRoundResponseProtobuf(response),
      600
    );
    for (let seq = 1; seq <= frames.fragmentCount; seq++) {
      app.verifyCallbacks.onFrame(frames.frameWithSequence(seq));
    }
    expect(app.getLastVerification()).not.toBeNull();
    expect(dom.byId.get('verifyResultSubstage')!.hidden).toBe(false);

    // Click top stepper "2 Sign" -> clears lastVerification.
    dom.stepBtns[1].click();
    expect(app.getStep()).toBe(2);
    expect(app.getLastVerification()).toBeNull();

    // Switch to Verify Address or Wrong Network -> Step 3 MUST be locked/disabled!
    app.selectScenario('verify-addr');
    expect(app.canEnterStep(3)).toBe(false);
    expect(dom.stepBtns[2].disabled).toBe(true);

    app.selectScenario('wrong-net');
    expect(app.canEnterStep(3)).toBe(false);
    expect(dom.stepBtns[2].disabled).toBe(true);

    // Switch back to Shielded Send and edit amount -> entering Step 3 opens scanner, NEVER stale result.
    app.selectScenario('shielded');
    dom.byId.get('amountInput')!.value = '0.75';
    dom.byId.get('amountInput')!.dispatch('input');
    expect(app.canEnterStep(3)).toBe(true);
    dom.stepBtns[2].click();
    expect(app.getStep()).toBe(3);
    expect(dom.byId.get('verifyScanSubstage')!.hidden).toBe(false);
    expect(dom.byId.get('verifyResultSubstage')!.hidden).toBe(true);
    expect(dom.byId.get('verifyContextMeta')!.innerHTML).toContain('0.75 ZEC');
    app.destroy();
  });

  it('prefers activeDeviceId over provisional enumeration fallback and falls back when removed', () => {
    const dual: CameraDevice[] = [
      { deviceId: 'cam-front', label: 'Front Camera' },
      { deviceId: 'cam-env', label: 'Back Camera' },
    ];
    expect(resolveCommittedCameraId(dual, null, null)).toBeNull();
    expect(resolveCommittedCameraId(dual, null, 'cam-env')).toBe('cam-env');
    expect(resolveCommittedCameraId(dual, 'cam-front', 'cam-env')).toBe('cam-env');
    expect(resolveCommittedCameraId(dual, 'cam-env', null)).toBe('cam-env');

    expect(chooseSelectedCameraId(dual, null, null)).toBe('cam-front');
    expect(chooseSelectedCameraId(dual, 'cam-front', 'cam-env')).toBe('cam-env');
    expect(chooseSelectedCameraId(dual, 'cam-env', null)).toBe('cam-env');

    const remaining: CameraDevice[] = [{ deviceId: 'cam-2', label: 'Continuity Camera' }];
    expect(resolveCommittedCameraId(remaining, 'cam-1', 'cam-1')).toBeNull();
    expect(chooseSelectedCameraId(remaining, 'cam-1', 'cam-1')).toBe('cam-2');
    expect(chooseSelectedCameraId([], 'cam-1', 'cam-1')).toBeNull();
    expect(
      chooseSelectedCameraId([{ deviceId: '', label: 'Camera 1' }], null, null)
    ).toBeNull();
  });

  it('keeps index.html Step 1 Option B DOM contract intact and omits #envTag', () => {
    const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
    expect(html).not.toContain('id="envTag"');
    expect(html).not.toContain('Testnet · Offline');

    // Step 1 Option B copy & reviewer connection checklist
    expect(html).toContain('Pair your air-gapped device by scanning its account QR.');
    expect(html).toContain('Open Vizor Vault on your phone');
    expect(html).toContain('Tap Connect Vizor Wallet → Show QR');
    expect(html).toContain('Hold the QR in front of your camera');
    expect(html).not.toContain('Testing without a second device?');
    expect(html).not.toMatch(/useSampleBtn|simulateVerifyBtn|connect-fallback/);
    expect(html).toContain('On your phone, tap the QR to show it full screen.');
    expect(html).toContain('If it looks blurry, move your phone back a little.');
    expect(html).toContain('Keep the whole QR in view');

    // All interactive DOM IDs bound by mountCompanionApp must remain present
    for (const requiredId of [
      'brandLink',
      'stage-1',
      'stage-2',
      'stage-3',
      'connectVideo',
      'connectDot',
      'connectStatus',
      'connectCameraWrap',
      'connectCameraSelect',
      'connectProgress',
      'connectError',
      'connectedAccountBar',
      'connectedAccountMeta',
      'switchAccountBtn',
      'stepInstruction',
      'stageGuardCard',
      'guardTitle',
      'guardBody',
      'guardSwitchBtn',
      'guardBackBtn',
      'qrPlate',
      'requestQr',
      'qrReadout',
      'qrControls',
      'addressPanel',
      'addressText',
      'qrZoomBtn',
      'copyAddressBtn',
      'editDisclosureBtn',
      'inlineEditor',
      'editDisclosureLabel',
      'amountInput',
      'memoField',
      'memoInput',
      'memoNote',
      'requestError',
      'scanResponseBtn',
      'verifyScanSubstage',
      'verifyResultSubstage',
      'verifyContextBar',
      'verifyContextMeta',
      'backToRequestBtn',
      'verifyVideo',
      'verifyDot',
      'verifyStatus',
      'verifyCameraWrap',
      'verifyCameraSelect',
      'verifyProgress',
      'verifyScanError',
      'resultEmblem',
      'resultIcon',
      'resultTitle',
      'resultSubtitle',
      'resultFootnote',
      'kvBinding',
      'kvDigestLabel',
      'kvDigest',
      'kvAccount',
      'tryAnotherBtn',
    ]) {
      expect(html.match(new RegExp(`id="${requiredId}"`, 'g')), requiredId).toHaveLength(1);
    }
  });

  it('places request editing in the guide and keeps guard, QR and density in the media column', () => {
    const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
    const sign = html.split('id="stage-2"')[1].split('</section>')[0];
    const [guide, media] = sign.split('class="stage-media');
    expect(guide).toContain('stage-card split-card');
    expect(guide).toContain('stage-guide');
    expect(guide).toContain('id="connectedAccountBar"');
    expect([...guide.matchAll(/data-scenario="([^"]+)"/g)].map((m) => m[1])).toEqual([
      'shielded', 'postQuantum', 'verify-addr', 'wrong-net',
      'key-upgrade', 'nu9-shielded', 'hybrid-send', 'verify-hybrid',
    ]);
    // Every tab sits in one of the two labelled groups, and exactly one starts selected.
    expect(guide.match(/class="pill-switcher"/g)).toHaveLength(2);
    expect(guide.match(/role="tab"/g)).toHaveLength(8);
    expect(guide.match(/aria-selected="true"/g)).toHaveLength(1);
    for (const id of [
      'stepInstruction', 'editDisclosureBtn', 'inlineEditor', 'requestError', 'scanResponseBtn',
    ]) {
      expect(guide).toContain(`id="${id}"`);
    }
    for (const id of [
      'stageGuardCard', 'qrPlate', 'requestQr', 'qrReadout', 'qrControls',
      'addressPanel', 'addressText', 'qrZoomBtn', 'copyAddressBtn',
    ]) {
      expect(media).toContain(`id="${id}"`);
    }
    expect([...media.matchAll(/data-density="([^"]+)"/g)].map((m) => m[1])).toEqual([
      'low', 'med', 'high',
    ]);
  });

  it('shares the scanner card and rail with Connect and keeps both overlays inside the viewfinder', () => {
    const html = readFileSync(new URL('../index.html', import.meta.url), 'utf8');
    const verify = html.split('id="stage-3"')[1].split('</section>')[0];
    const [guide, media] = verify.split('class="stage-media');
    expect(guide).toContain('stage-card split-card');
    expect(guide).toContain('id="verifyContextBar"');
    expect(guide).toContain('← Back to Request QR');
    expect(guide).toContain('Scan signed response');
    expect(guide.match(/class="connect-step"/g)).toHaveLength(2);
    expect(guide).toContain('Approve on Vizor Vault');
    expect(guide).toContain(
      'Review the details on your phone and slide to sign. Then tap the QR to show it full screen.'
    );
    expect(guide).toContain('Hold the response QR in front of your camera');
    expect(guide).toContain(
      'If it looks blurry, move your phone back a little. Signatures verify locally in your browser.'
    );
    expect(guide).not.toContain('Testing without a second device?');
    expect(guide).not.toContain('id="simulateVerifyBtn"');
    expect(media).toContain('class="viewfinder connect-viewfinder"');
    expect(media).toContain('Keep the whole QR in view');
    expect(media).toMatch(
      /id="verifyProgress" hidden><\/div>\s*<p [^>]*id="verifyScanError" role="alert" hidden><\/p>\s*<\/div>/
    );
    expect(media).toContain('stage-card result-card" id="verifyResultSubstage" hidden');
  });
});

// ── WebcamQrScanner Concurrency & Lifecycle Tests (B11-R20-02 / B11-R20-03) ─
interface MockTrack {
  deviceId: string;
  readyState: 'live' | 'ended';
  stopCalls: number;
  stop: () => void;
  getSettings: () => { deviceId: string };
  addEventListener: (type: string, fn: () => void) => void;
  removeEventListener: (type: string, fn: () => void) => void;
  emitEnded: () => void;
  endedListenerCount: () => number;
}

function createMockStream(deviceId: string): { stream: MediaStream; track: MockTrack } {
  const endedListeners = new Set<() => void>();
  const track: MockTrack = {
    deviceId,
    readyState: 'live',
    stopCalls: 0,
    stop() {
      this.stopCalls += 1;
      this.readyState = 'ended';
    },
    getSettings() {
      return { deviceId };
    },
    addEventListener(type, fn) {
      if (type === 'ended') endedListeners.add(fn);
    },
    removeEventListener(type, fn) {
      if (type === 'ended') endedListeners.delete(fn);
    },
    emitEnded() {
      this.readyState = 'ended';
      for (const fn of [...endedListeners]) fn();
    },
    endedListenerCount() {
      return endedListeners.size;
    },
  };
  const stream = {
    getTracks: () => [track],
    getVideoTracks: () => [track],
  } as unknown as MediaStream;
  return { stream, track };
}

function deferred<T>() {
  let resolve!: (val: T) => void;
  let reject!: (err: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

describe('NU9 key upgrade, shielded, hybrid send and hybrid address scenarios in the UI', () => {
  const load = (name: string) =>
    JSON.parse(readFileSync(new URL(`./fixtures/${name}.json`, import.meta.url), 'utf8')) as {
      account: string;
      hybridAddr: string;
      resp: string[];
    };
  const accountFrame = (body: Uint8Array) =>
    new QrFrameEncoder(MessageKind.Account, body, 1536, 1).frameWithSequence(1);
  const mount = () => {
    const dom = createFakeCompanionDocument();
    const rendered: Array<Uint8Array | string> = [];
    const app = mountCompanionApp({
      doc: dom.doc,
      wasmReadyOverride: () => true,
      renderQr: (_svg, data) => rendered.push(data),
      createScanner: createNoopScannerFactory().createScanner,
    });
    return { app, rendered, get: (id: string) => dom.byId.get(id)! };
  };

  beforeAll(async () => {
    await initWasmEngine();
  });

  // Vault signed these responses for the default 0.25 ZEC request of each scenario.
  it.each([
    ['key-upgrade', 'mainnet-key-upgrade', 'Key upgrade verified', 'Proof digest', 'Key upgrade'],
    ['nu9-shielded', 'mainnet-nu9-shielded', 'Signature verified', 'Signature digest', 'NU9 shielded'],
    ['hybrid-send', 'testnet-hybrid-send', 'Signature verified', 'Signature digest', 'Hybrid'],
  ] as const)('signs and verifies %s end to end', (scenario, fixture, title, digestLabel, label) => {
    const vector = load(fixture);
    const { app, get } = mount();
    app.connectCallbacks.onFrame(accountFrame(hexToBytes(vector.account)));
    expect(app.getStep()).toBe(2);
    app.selectScenario(scenario);
    expect(get(`pill-${scenario}`).classList.contains('is-active')).toBe(true);
    const [child] = app.getActiveRequest()!.children;
    expect('hwks' in child).toBe(true);
    expect(get('stageGuardCard').hidden).toBe(true);
    expect(get('qrReadout').innerHTML).toContain(`<span>${label}</span>`);
    expect(get('scanResponseBtn').hidden).toBe(false);
    expect(get('memoField').hidden).toBe(scenario === 'key-upgrade');
    expect(get('addressPanel').hidden).toBe(true);
    expect(app.canEnterStep(3)).toBe(true);

    get('scanResponseBtn').click();
    expect(app.getStep()).toBe(3);
    expect(get('verifyContextMeta').innerHTML).toContain(label);
    for (const frame of vector.resp) app.verifyCallbacks.onFrame(hexToBytes(frame));
    expect(get('verifyScanError').hidden).toBe(true);
    const verified = app.getLastVerification()!;
    expect(verified.result.reason).toBeUndefined();
    expect(verified.result.cryptoVerified).toBe(true);
    expect(verified.scenario).toBe(scenario);
    expect(get('resultTitle').textContent).toBe(title);
    expect(get('kvDigestLabel').textContent).toBe(digestLabel);
    expect(get('kvBinding').innerHTML).toContain('Matched');
    expect(get('resultEmblem').classList.contains('is-error')).toBe(false);

    // An edited amount is another request: the same response no longer verifies.
    app.setStep(2);
    get('amountInput').value = '0.26';
    get('amountInput').dispatch('input');
    expect(app.getLastVerification()).toBeNull();
    get('scanResponseBtn').click();
    for (const frame of vector.resp) app.verifyCallbacks.onFrame(hexToBytes(frame));
    expect(app.getLastVerification()!.result.ok).toBe(false);
    expect(get('resultTitle').textContent).toBe('Verification failed');
    expect(get('resultEmblem').classList.contains('is-error')).toBe(true);
    app.destroy();
  });

  it('never reads an NU9 response as the answer to a PCZT request', () => {
    const vector = load('mainnet-nu9-shielded');
    const { app, get } = mount();
    app.connectCallbacks.onFrame(accountFrame(hexToBytes(vector.account)));
    app.selectScenario('nu9-shielded');
    const nu9 = app.getActiveRequest();
    app.selectScenario('shielded');
    expect(app.getActiveRequest()).not.toBe(nu9);
    get('scanResponseBtn').click();
    expect(app.getStep()).toBe(3);
    for (const frame of vector.resp) app.verifyCallbacks.onFrame(hexToBytes(frame));
    expect(app.getLastVerification()).toBeNull();
    expect(get('verifyScanError').hidden).toBe(false);
    expect(get('verifyResultSubstage').hidden).toBe(true);
    app.destroy();
  });

  it('shows the hybrid receive address as one byte-mode QR with its text and length', () => {
    for (const [fixture, length] of [['mainnet-key-upgrade', 2621], ['testnet-hybrid-send', 2625]] as const) {
      const vector = load(fixture);
      const { app, rendered, get } = mount();
      app.connectCallbacks.onFrame(accountFrame(hexToBytes(vector.account)));
      app.selectScenario('verify-hybrid');
      const payload = rendered.at(-1)!;
      // Bytes, not a string: one byte-mode segment keeps the lowercase address exact.
      expect(payload).toBeInstanceOf(Uint8Array);
      expect(new TextDecoder().decode(payload as Uint8Array)).toBe(vector.hybridAddr);
      expect(get('addressText').value).toBe(vector.hybridAddr);
      expect(get('addressPanel').hidden).toBe(false);
      expect(get('qrReadout').innerHTML).toContain('Hybrid address');
      expect(get('qrReadout').innerHTML).toContain(`${length.toLocaleString('en-US')} characters`);
      expect(get('stepInstruction').innerHTML).toContain('<strong>My address</strong>');
      expect(get('stepInstruction').innerHTML).toContain('hybrid address belongs to your vault');
      expect(get('qrPlate').classList.contains('is-dense')).toBe(true);
      expect(get('stage-2').classList.contains('is-dense-qr')).toBe(true);
      // An address is checked on the phone. Nothing is signed and nothing comes back.
      expect(app.getActiveRequest()).toBeNull();
      expect(get('scanResponseBtn').hidden).toBe(true);
      expect(get('editDisclosureBtn').hidden).toBe(true);
      expect(get('qrControls').hidden).toBe(true);
      expect(app.canEnterStep(3)).toBe(false);

      get('qrZoomBtn').click();
      expect(get('qrPlate').classList.contains('is-zoomed')).toBe(true);
      expect(get('qrZoomBtn').getAttribute('aria-pressed')).toBe('true');
      get('qrPlate').click();
      expect(get('qrPlate').classList.contains('is-zoomed')).toBe(false);

      // The classic address keeps its own string QR and the standard plate.
      app.selectScenario('verify-addr');
      expect(typeof rendered.at(-1)).toBe('string');
      expect(get('addressPanel').hidden).toBe(true);
      expect(get('addressText').value).toBe('');
      expect(get('qrPlate').classList.contains('is-dense')).toBe(false);
      expect(get('stage-2').classList.contains('is-dense-qr')).toBe(false);
      expect(get('stepInstruction').innerHTML).toContain('scan icon at the top right');
      app.destroy();
    }
  });

  it('asks for a new account QR when the connected one has no NU9 keys', () => {
    const vector = load('testnet-hybrid-send');
    const full = decodeAccountExportProtobuf(hexToBytes(vector.account));
    const withoutNu9 = new ProtoWriter()
      .uint32(2, full.network)
      .bytes(4, full.seedFingerprint)
      .string(5, full.canonicalUfvk)
      .bytes(6, full.accountCommitment)
      .finish();
    const { app, get } = mount();
    app.connectCallbacks.onFrame(accountFrame(withoutNu9));
    expect(app.getActiveRequest()).not.toBeNull();
    for (const scenario of ['key-upgrade', 'nu9-shielded', 'hybrid-send', 'verify-hybrid'] as const) {
      app.selectScenario(scenario);
      expect(get('stageGuardCard').hidden).toBe(false);
      expect(get('guardTitle').textContent).toBe('Connect NU9 keys');
      expect(get('guardSwitchBtn').textContent).toBe('Scan account QR');
      expect(app.getActiveRequest()).toBeNull();
      expect(app.canEnterStep(3)).toBe(false);
      expect(get('qrPlate').hidden).toBe(true);
      expect(get('scanResponseBtn').hidden).toBe(true);
      expect(get('addressPanel').hidden).toBe(true);
    }
    // The other scenarios still work for this account.
    app.selectScenario('shielded');
    expect(get('stageGuardCard').hidden).toBe(true);
    expect(app.getActiveRequest()).not.toBeNull();

    // Scanning the current account QR resumes the chosen NU9 scenario.
    app.selectScenario('hybrid-send');
    get('guardSwitchBtn').click();
    expect(app.getStep()).toBe(1);
    expect(get('postQuantumGuide').hidden).toBe(true);
    app.connectCallbacks.onFrame(accountFrame(hexToBytes(vector.account)));
    expect(app.getStep()).toBe(2);
    expect(app.getScenario()).toBe('hybrid-send');
    expect(get('stageGuardCard').hidden).toBe(true);
    expect(app.getActiveRequest()).not.toBeNull();
    expect(app.canEnterStep(3)).toBe(true);
    app.destroy();
  });

  it('keeps the editor open on a memo Vault would refuse and has no memo for a key upgrade', () => {
    const vector = load('mainnet-nu9-shielded');
    const { app, get } = mount();
    app.connectCallbacks.onFrame(accountFrame(hexToBytes(vector.account)));
    const memo = get('memoInput');
    for (const scenario of ['nu9-shielded', 'hybrid-send'] as const) {
      app.selectScenario(scenario);
      memo.value = 'Caf\u00e9 \u2615';
      memo.dispatch('input');
      expect(app.getActiveRequest()).toBeNull();
      expect(app.canEnterStep(3)).toBe(false);
      expect(get('requestError').hidden).toBe(false);
      expect(get('requestError').textContent).toMatch(/plain text only/);
      expect(memo.getAttribute('aria-invalid')).toBe('true');
      expect(get('amountInput').getAttribute('aria-invalid')).toBeNull();
      expect(get('inlineEditor').classList.contains('is-open')).toBe(true);
      expect(get('qrPlate').hidden).toBe(true);
      expect(get('stageGuardCard').hidden).toBe(true);

      memo.value = 'Invoice #7';
      memo.dispatch('input');
      expect(memo.getAttribute('aria-invalid')).toBeNull();
      expect(get('requestError').hidden).toBe(true);
      expect(get('qrPlate').hidden).toBe(false);
      expect(app.getActiveRequest()).not.toBeNull();
      memo.value = 'Caf\u00e9 \u2615';
    }
    // The Ironwood PCZT scenario carries any UTF-8 memo.
    app.selectScenario('shielded');
    expect(app.getActiveRequest()).not.toBeNull();
    expect(get('requestError').hidden).toBe(true);
    expect(memo.getAttribute('aria-invalid')).toBeNull();

    app.selectScenario('key-upgrade');
    expect(app.getActiveRequest()).not.toBeNull();
    expect(get('memoField').hidden).toBe(true);
    expect(get('memoNote').hidden).toBe(false);
    expect(get('memoNote').textContent).toMatch(/key upgrade/);
    expect(get('editDisclosureLabel').textContent).toBe('Edit amount');
    expect(get('stepInstruction').innerHTML).toContain('key upgrade');
    app.selectScenario('postQuantum');
    expect(get('memoNote').textContent).toMatch(/post-quantum payment/);
    app.destroy();
  });
});

describe('WebcamQrScanner generation isolation & browser camera lifecycle (B11-R20-02 / B11-R20-03)', () => {
  afterEach(() => {
    vi.unstubAllGlobals();
  });

  function setupBrowserMediaHarness(options?: {
    devices?: Array<{ kind: string; deviceId: string; label: string }>;
    getUserMedia?: (c: MediaStreamConstraints) => Promise<MediaStream>;
  }) {
    let visibilityState: DocumentVisibilityState = 'visible';
    const docListeners = new Map<string, Set<() => void>>();
    const winListeners = new Map<string, Set<() => void>>();
    const mediaListeners = new Map<string, Set<() => void>>();
    let nextRafId = 1;
    const pendingRafs = new Map<number, (ts: number) => void>();

    let devicesList = options?.devices ?? [
      { kind: 'videoinput', deviceId: 'cam-a', label: 'Built-in Camera' },
      { kind: 'videoinput', deviceId: 'cam-b', label: 'iPhone Camera' },
    ];

    const mediaDevices = {
      enumerateDevices: vi.fn(async () => devicesList),
      getUserMedia: vi.fn(
        options?.getUserMedia ??
          (async () => createMockStream('cam-a').stream)
      ),
      addEventListener(type: string, fn: () => void) {
        if (!mediaListeners.has(type)) mediaListeners.set(type, new Set());
        mediaListeners.get(type)!.add(fn);
      },
      removeEventListener(type: string, fn: () => void) {
        mediaListeners.get(type)?.delete(fn);
      },
    };

    vi.stubGlobal('navigator', { mediaDevices });
    vi.stubGlobal('document', {
      get visibilityState() {
        return visibilityState;
      },
      createElement: () => ({ getContext: () => null }),
      addEventListener(type: string, fn: () => void) {
        if (!docListeners.has(type)) docListeners.set(type, new Set());
        docListeners.get(type)!.add(fn);
      },
      removeEventListener(type: string, fn: () => void) {
        docListeners.get(type)?.delete(fn);
      },
    });
    vi.stubGlobal('window', {
      addEventListener(type: string, fn: () => void) {
        if (!winListeners.has(type)) winListeners.set(type, new Set());
        winListeners.get(type)!.add(fn);
      },
      removeEventListener(type: string, fn: () => void) {
        winListeners.get(type)?.delete(fn);
      },
    });
    vi.stubGlobal('requestAnimationFrame', (cb: (ts: number) => void) => {
      const id = nextRafId++;
      pendingRafs.set(id, cb);
      return id;
    });
    vi.stubGlobal('cancelAnimationFrame', (id: number) => {
      pendingRafs.delete(id);
    });

    const videoEl = new FakeElement('video') as unknown as HTMLVideoElement;

    return {
      videoEl,
      mediaDevices,
      pendingRafs,
      setDevices(next: Array<{ kind: string; deviceId: string; label: string }>) {
        devicesList = next;
      },
      emitDeviceChange() {
        for (const fn of [...(mediaListeners.get('devicechange') ?? [])]) fn();
      },
      setVisibility(state: DocumentVisibilityState) {
        visibilityState = state;
        for (const fn of [...(docListeners.get('visibilitychange') ?? [])]) fn();
      },
      emitWindow(type: 'pagehide' | 'beforeunload') {
        for (const fn of [...(winListeners.get(type) ?? [])]) fn();
      },
      listenerCounts() {
        return {
          devicechange: mediaListeners.get('devicechange')?.size ?? 0,
          visibilitychange: docListeners.get('visibilitychange')?.size ?? 0,
          pagehide: winListeners.get('pagehide')?.size ?? 0,
          beforeunload: winListeners.get('beforeunload')?.size ?? 0,
        };
      },
    };
  }

  it('stops superseded MediaStreams and prevents duplicate rAF loops across overlapping start() calls', async () => {
    const gumA = deferred<MediaStream>();
    const gumAEntered = deferred<void>();
    const gumB = deferred<MediaStream>();
    const gumBEntered = deferred<void>();
    let callIdx = 0;
    const harness = setupBrowserMediaHarness({
      getUserMedia: () => {
        if (callIdx++ === 0) {
          gumAEntered.resolve();
          return gumA.promise;
        }
        gumBEntered.resolve();
        return gumB.promise;
      },
    });

    const statuses: string[] = [];
    const errors: string[] = [];
    const scanner = new WebcamQrScanner(harness.videoEl, {
      onFrame: () => {},
      onStatus: (s) => statuses.push(s),
      onError: (e) => errors.push(e),
    });

    // Launch start('cam-a') until getUserMedia is actually in flight, then supersede with start('cam-b').
    const pA = scanner.start('cam-a');
    await gumAEntered.promise;
    const pB = scanner.start('cam-b');
    await gumBEntered.promise;

    const mockA = createMockStream('cam-a');
    const mockB = createMockStream('cam-b');

    // Resolve newer stream B first, then resolve stale stream A afterwards!
    gumB.resolve(mockB.stream);
    await pB;
    expect(harness.videoEl.srcObject).toBe(mockB.stream);
    expect(harness.pendingRafs.size).toBe(1);

    gumA.resolve(mockA.stream);
    await pA;

    // Superseded stream A MUST be stopped immediately, B stays live, only 1 rAF loop active!
    expect(mockA.track.stopCalls).toBe(1);
    expect(mockB.track.stopCalls).toBe(0);
    expect(harness.videoEl.srcObject).toBe(mockB.stream);
    expect(harness.pendingRafs.size).toBe(1);
    expect(errors).toEqual([]);
    expect(statuses.at(-1)).toBe('Camera ready');

    scanner.stop();
    expect(mockB.track.stopCalls).toBe(1);
    expect(harness.pendingRafs.size).toBe(0);
    expect(harness.listenerCounts()).toEqual({
      devicechange: 0,
      visibilitychange: 0,
      pagehide: 0,
      beforeunload: 0,
    });
  });

  it('ignores stale start() rejection after a newer start() succeeded and cleans up listeners on real failure/stop()', async () => {
    const gumA = deferred<MediaStream>();
    const gumAEntered = deferred<void>();
    const gumB = deferred<MediaStream>();
    const gumBEntered = deferred<void>();
    let callIdx = 0;
    const harness = setupBrowserMediaHarness({
      getUserMedia: () => {
        if (callIdx++ === 0) {
          gumAEntered.resolve();
          return gumA.promise;
        }
        gumBEntered.resolve();
        return gumB.promise;
      },
    });

    const errors: string[] = [];
    const statuses: string[] = [];
    const scanner = new WebcamQrScanner(harness.videoEl, {
      onFrame: () => {},
      onStatus: (s) => statuses.push(s),
      onError: (e) => errors.push(e),
    });

    const pA = scanner.start('cam-a');
    await gumAEntered.promise;
    const pB = scanner.start('cam-b');
    await gumBEntered.promise;

    const mockB = createMockStream('cam-b');
    gumB.resolve(mockB.stream);
    await pB;

    // Now reject stale start A -> must NOT tear down live stream B or emit an error!
    gumA.reject(new Error('Stale permission failure'));
    await pA;
    expect(mockB.track.stopCalls).toBe(0);
    expect(harness.videoEl.srcObject).toBe(mockB.stream);
    expect(errors).toEqual([]);
    expect(statuses.at(-1)).toBe('Camera ready');

    scanner.stop();

    // Also test stop() during an in-flight getUserMedia() AND real startup failure listener cleanup.
    const gumC = deferred<MediaStream>();
    const gumCEntered = deferred<void>();
    const gumD = deferred<MediaStream>();
    const gumDEntered = deferred<void>();
    harness.mediaDevices.getUserMedia
      .mockImplementationOnce(() => {
        gumCEntered.resolve();
        return gumC.promise;
      })
      .mockImplementationOnce(() => {
        gumDEntered.resolve();
        return gumD.promise;
      });

    const pC = scanner.start('cam-a');
    await gumCEntered.promise;
    scanner.stop();
    const mockC = createMockStream('cam-a');
    gumC.resolve(mockC.stream);
    await pC;
    expect(mockC.track.stopCalls).toBe(1);
    expect(harness.videoEl.srcObject).toBeNull();
    expect(harness.pendingRafs.size).toBe(0);

    // Real failure removes all environment/devicechange listeners cleanly.
    const pD = scanner.start('cam-a');
    await gumDEntered.promise;
    gumD.reject(new Error('NotAllowedError: Permission denied'));
    await pD;
    expect(errors).toEqual(['NotAllowedError: Permission denied']);
    expect(statuses.at(-1)).toBe('Camera paused');
    expect(harness.listenerCounts()).toEqual({
      devicechange: 0,
      visibilitychange: 0,
      pagehide: 0,
      beforeunload: 0,
    });
  });

  it('stops active camera capture on hidden tab, pagehide/beforeunload, ended track, and unplugged active device', async () => {
    let activeMock = createMockStream('cam-a');
    const harness = setupBrowserMediaHarness({
      getUserMedia: async () => activeMock.stream,
    });

    const statuses: string[] = [];
    const errors: string[] = [];
    const seenDevices: Array<{ devices: CameraDevice[]; activeId: string | null }> = [];
    const scanner = new WebcamQrScanner(harness.videoEl, {
      onFrame: () => {},
      onStatus: (s) => statuses.push(s),
      onError: (e) => errors.push(e),
      onDevices: (devices, activeId) => seenDevices.push({ devices, activeId }),
    });

    // 1. visibilitychange -> hidden stops track immediately.
    await scanner.start('cam-a');
    expect(activeMock.track.stopCalls).toBe(0);
    expect(harness.pendingRafs.size).toBe(1);
    harness.setVisibility('hidden');
    expect(activeMock.track.stopCalls).toBe(1);
    expect(harness.videoEl.srcObject).toBeNull();
    expect(harness.pendingRafs.size).toBe(0);
    expect(statuses.at(-1)).toBe('Camera paused');

    // 2. pagehide stops track immediately.
    harness.setVisibility('visible');
    activeMock = createMockStream('cam-a');
    await scanner.start('cam-a');
    expect(activeMock.track.stopCalls).toBe(0);
    harness.emitWindow('pagehide');
    expect(activeMock.track.stopCalls).toBe(1);
    expect(harness.videoEl.srcObject).toBeNull();

    // 3. MediaStreamTrack 'ended' (revoked permission / unplugged) stops scanner and notifies UI.
    activeMock = createMockStream('cam-a');
    await scanner.start('cam-a');
    expect(activeMock.track.endedListenerCount()).toBe(1);
    activeMock.track.emitEnded();
    await Promise.resolve();
    expect(activeMock.track.stopCalls).toBe(1);
    expect(activeMock.track.endedListenerCount()).toBe(0);
    expect(harness.videoEl.srcObject).toBeNull();
    expect(harness.pendingRafs.size).toBe(0);
    expect(statuses.at(-1)).toBe('Camera paused');
    expect(errors.at(-1)).toMatch(/disconnected|revoked/);

    // 4. 'devicechange' removing active camera stops scanner and reports null activeDeviceId.
    activeMock = createMockStream('cam-a');
    await scanner.start('cam-a');
    harness.setDevices([{ kind: 'videoinput', deviceId: 'cam-b', label: 'iPhone Camera' }]);
    harness.emitDeviceChange();
    await new Promise((r) => setTimeout(r, 0));
    expect(activeMock.track.stopCalls).toBe(1);
    expect(harness.videoEl.srcObject).toBeNull();
    expect(seenDevices.at(-1)).toEqual({
      devices: [{ deviceId: 'cam-b', label: 'iPhone Camera' }],
      activeId: null,
    });
    expect(statuses.at(-1)).toBe('Camera paused');
  });

  it('syncs camera dropdown to acquired environment camera when devices[0] differs, enables switching to devices[0], and preserves camera into Step 3', async () => {
    const initialGum = deferred<MediaStream>();
    const initialGumEntered = deferred<void>();
    const switchFrontGumEntered = deferred<void>();
    const step3GumEntered = deferred<void>();
    const createdMocks: Array<{ deviceId: string; track: MockTrack }> = [];

    const harness = setupBrowserMediaHarness({
      devices: [
        { kind: 'videoinput', deviceId: 'cam-front', label: 'Front Camera' },
        { kind: 'videoinput', deviceId: 'cam-env', label: 'Back Environment Camera' },
      ],
      getUserMedia: async (constraints) => {
        const video = constraints.video as MediaTrackConstraints | boolean | undefined;
        const exactId =
          typeof video === 'object' &&
          video !== null &&
          typeof video.deviceId === 'object' &&
          video.deviceId !== null &&
          'exact' in video.deviceId
            ? (video.deviceId.exact as string)
            : null;

        if (exactId === null) {
          initialGumEntered.resolve();
          return initialGum.promise;
        }
        const mock = createMockStream(exactId);
        createdMocks.push({ deviceId: exactId, track: mock.track });
        if (exactId === 'cam-front') {
          switchFrontGumEntered.resolve();
        } else if (exactId === 'cam-env') {
          step3GumEntered.resolve();
        }
        return mock.stream;
      },
    });

    const dom = createFakeCompanionDocument();
    const app = mountCompanionApp({
      doc: dom.doc,
      wasmReadyOverride: () => true,
      wasmInitPromise: Promise.resolve(),
      renderQr: () => {},
    });

    // 1. Pre-acquisition enumeration runs before getUserMedia resolves:
    //    devices[0] ('cam-front') is shown provisionally while no stream is active yet.
    await initialGumEntered.promise;
    const connectSelect = dom.byId.get('connectCameraSelect')!;
    const verifySelect = dom.byId.get('verifyCameraSelect')!;
    expect(dom.byId.get('connectCameraWrap')!.hidden).toBe(false);
    expect(connectSelect.value).toBe('cam-front');

    // 2. getUserMedia({ facingMode: { ideal: 'environment' } }) resolves with 'cam-env' (!== devices[0]).
    //    Dropdown MUST synchronize to 'cam-env' instead of staying stuck on 'cam-front'.
    const initialEnvMock = createMockStream('cam-env');
    initialGum.resolve(initialEnvMock.stream);
    await vi.waitFor(() => {
      expect(dom.byId.get('connectStatus')!.textContent).toBe('Camera ready');
    });

    expect(connectSelect.value).toBe('cam-env');
    expect(verifySelect.value).toBe('cam-env');
    expect(
      connectSelect.children.map((opt) => ({ value: opt.value, selected: opt.selected }))
    ).toEqual([
      { value: 'cam-front', selected: false },
      { value: 'cam-env', selected: true },
    ]);

    // 3. Entering Step 3 response scanning without touching the dropdown MUST request
    //    the acquired 'cam-env' camera used to connect, NOT devices[0] ('cam-front').
    app.connectCallbacks.onFrame(hexToBytes(SAMPLE_TESTNET_ACCOUNT_FRAME_HEX));
    expect(app.getStep()).toBe(2);
    expect(initialEnvMock.track.stopCalls).toBe(1);

    dom.byId.get('scanResponseBtn')!.click();
    expect(app.getStep()).toBe(3);
    await step3GumEntered.promise;
    await vi.waitFor(() => {
      expect(dom.byId.get('verifyStatus')!.textContent).toBe('Camera ready');
    });
    expect(harness.mediaDevices.getUserMedia).toHaveBeenLastCalledWith({
      video: expect.objectContaining({ deviceId: { exact: 'cam-env' } }),
      audio: false,
    });
    expect(verifySelect.value).toBe('cam-env');

    // 4. Subsequent user switch to devices[0] ('cam-front') transitions value 'cam-env' -> 'cam-front',
    //    stops 'cam-env', acquires 'cam-front', and keeps 'cam-front' selected across refreshDevices().
    expect(verifySelect.value).not.toBe('cam-front');
    verifySelect.value = 'cam-front';
    verifySelect.dispatch('change');
    await switchFrontGumEntered.promise;
    await vi.waitFor(() => {
      expect(verifySelect.value).toBe('cam-front');
      expect(dom.byId.get('verifyStatus')!.textContent).toBe('Camera ready');
    });

    const step3EnvMock = createdMocks.find((m) => m.deviceId === 'cam-env')!;
    const switchedFrontMock = createdMocks.find((m) => m.deviceId === 'cam-front')!;
    expect(step3EnvMock.track.stopCalls).toBe(1);
    expect(switchedFrontMock.track.stopCalls).toBe(0);
    expect(harness.mediaDevices.getUserMedia).toHaveBeenLastCalledWith({
      video: expect.objectContaining({ deviceId: { exact: 'cam-front' } }),
      audio: false,
    });
    expect(verifySelect.value).toBe('cam-front');
    expect(connectSelect.value).toBe('cam-front');

    app.destroy();
    expect(switchedFrontMock.track.stopCalls).toBe(1);
  });

  /** Runs the scanner's pending animation frame and lets its async decode settle. */
  async function runScan(harness: ReturnType<typeof setupBrowserMediaHarness>, ts: number) {
    const [id, frame] = [...harness.pendingRafs][0];
    harness.pendingRafs.delete(id);
    frame(ts);
    await Promise.resolve();
    await Promise.resolve();
  }

  function setupScanCanvas(harness: ReturnType<typeof setupBrowserMediaHarness>) {
    const image = { data: new Uint8ClampedArray(4), width: 1920, height: 1080 };
    const ctx = { drawImage: vi.fn(), getImageData: vi.fn(() => image) };
    vi.stubGlobal('document', {
      ...document,
      visibilityState: 'visible',
      createElement: () => ({ getContext: () => ctx }),
    });
    Object.assign(harness.videoEl, { videoWidth: 1920, videoHeight: 1080 });
    return { ctx, image };
  }

  it('asks for a 1080p stream and decodes the whole camera frame', async () => {
    const harness = setupBrowserMediaHarness();
    const { ctx, image } = setupScanCanvas(harness);
    const payload = Uint8Array.of(0, 0xff, 0x80, 7);
    vi.mocked(decodeQr).mockResolvedValueOnce(payload);
    const onFrame = vi.fn();
    const scanner = new WebcamQrScanner(harness.videoEl, { onFrame });

    await scanner.start('cam-a');
    expect(harness.mediaDevices.getUserMedia).toHaveBeenCalledWith({
      video: {
        deviceId: { exact: 'cam-a' },
        width: { ideal: 1920 },
        height: { ideal: 1080 },
        frameRate: { ideal: 30 },
      },
      audio: false,
    });

    await runScan(harness, 1000);
    expect(ctx.getImageData).toHaveBeenCalledWith(0, 0, 1920, 1080);
    expect(decodeQr).toHaveBeenLastCalledWith(image);
    expect(onFrame).toHaveBeenCalledExactlyOnceWith(payload);
    scanner.stop();
  });

  it('drops a QR that finishes decoding after the scanner stops', async () => {
    const harness = setupBrowserMediaHarness();
    setupScanCanvas(harness);
    const decoding = deferred<Uint8Array | null>();
    vi.mocked(decodeQr).mockReturnValueOnce(decoding.promise);
    const onFrame = vi.fn();
    const scanner = new WebcamQrScanner(harness.videoEl, { onFrame });

    await scanner.start();
    await runScan(harness, 1000);
    scanner.stop();
    decoding.resolve(Uint8Array.of(1));
    await decoding.promise;
    await Promise.resolve();

    expect(onFrame).not.toHaveBeenCalled();
    expect(harness.pendingRafs.size).toBe(0);
  });

  it('stops the camera and reports when the decoder cannot load', async () => {
    const mock = createMockStream('cam-a');
    const harness = setupBrowserMediaHarness({ getUserMedia: async () => mock.stream });
    vi.mocked(loadQrDecoder).mockRejectedValueOnce(new Error('QR reader failed to load.'));
    const onError = vi.fn();
    const onStatus = vi.fn();
    const scanner = new WebcamQrScanner(harness.videoEl, { onFrame: vi.fn(), onError, onStatus });

    await scanner.start();

    expect(onError).toHaveBeenCalledWith('QR reader failed to load.');
    expect(onStatus).toHaveBeenLastCalledWith('Camera paused');
    expect(mock.track.stopCalls).toBe(1);
    expect(harness.pendingRafs.size).toBe(0);
  });
});

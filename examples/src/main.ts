import './style.css';
import {
  AccountExport,
  NetworkId,
  PoolId,
  SigningRoundRequest,
  UR_TYPES,
  VerificationResult,
  bytesToHex,
  createRequestUrEncoder,
  decodeAccountExportCbor,
  decodeSigningRoundResponseCbor,
  networkLabel,
  verifySigningRoundResponse,
} from './protocol/protocol';
import {
  DemoScenario,
  buildDemoSigningRequest,
  buildSimulatedResponse,
  loadSampleTestnetAccount,
} from './protocol/sample';
import { UrEncoder, UrReassembler } from './protocol/ur';
import { renderQrToSvg } from './qr/render';
import { type CameraDevice, WebcamQrScanner } from './qr/scanner';
import {
  buildLiveOrchardRequest,
  buildLiveQuantumRequest,
  initWasmEngine,
  isWasmReady,
  verifyLiveRoundResponse,
} from './wasm/engine';

type Density = 'low' | 'med' | 'high';

const DENSITY_BYTES: Record<Density, number> = {
  low: 160,
  med: 360,
  high: 720,
};

const DENSITY_LABEL: Record<Density, string> = {
  low: 'Low',
  med: 'Med',
  high: 'High',
};

const FOUNTAIN_INTERVAL_MS = 280;

// DOM references
const envTag = document.getElementById('envTag') as HTMLDivElement;
const stepButtons = Array.from(document.querySelectorAll<HTMLButtonElement>('.step-btn'));
const stages = [1, 2, 3].map((n) => document.getElementById(`stage-${n}`) as HTMLElement);

// Step 1
const connectVideo = document.getElementById('connectVideo') as HTMLVideoElement;
const connectDot = document.getElementById('connectDot') as HTMLSpanElement;
const connectStatus = document.getElementById('connectStatus') as HTMLSpanElement;
const connectCameraSelect = document.getElementById('connectCameraSelect') as HTMLSelectElement;
const connectProgress = document.getElementById('connectProgress') as HTMLDivElement;
const connectError = document.getElementById('connectError') as HTMLParagraphElement;
const useSampleBtn = document.getElementById('useSampleBtn') as HTMLButtonElement;

// Step 2
const pillButtons = Array.from(document.querySelectorAll<HTMLButtonElement>('.pill-btn'));
const requestQrSvg = document.getElementById('requestQr') as unknown as SVGSVGElement;
const qrReadout = document.getElementById('qrReadout') as HTMLDivElement;
const scenarioNote = document.getElementById('scenarioNote') as HTMLParagraphElement;
const qrControls = document.getElementById('qrControls') as HTMLDivElement;
const editDisclosureBtn = document.getElementById('editDisclosureBtn') as HTMLButtonElement;
const inlineEditor = document.getElementById('inlineEditor') as HTMLDivElement;
const amountInput = document.getElementById('amountInput') as HTMLInputElement;
const memoInput = document.getElementById('memoInput') as HTMLInputElement;
const densityDots = Array.from(document.querySelectorAll<HTMLButtonElement>('.density-dot'));
const densityLabel = document.getElementById('densityLabel') as HTMLSpanElement;
const scanResponseBtn = document.getElementById('scanResponseBtn') as HTMLButtonElement;

// Step 3
const verifyScanSubstage = document.getElementById('verifyScanSubstage') as HTMLDivElement;
const verifyResultSubstage = document.getElementById('verifyResultSubstage') as HTMLDivElement;
const verifyVideo = document.getElementById('verifyVideo') as HTMLVideoElement;
const verifyDot = document.getElementById('verifyDot') as HTMLSpanElement;
const verifyStatus = document.getElementById('verifyStatus') as HTMLSpanElement;
const verifyCameraSelect = document.getElementById('verifyCameraSelect') as HTMLSelectElement;
const verifyProgress = document.getElementById('verifyProgress') as HTMLDivElement;
const verifyScanError = document.getElementById('verifyScanError') as HTMLParagraphElement;
const simulateVerifyBtn = document.getElementById('simulateVerifyBtn') as HTMLButtonElement;
const resultEmblem = document.getElementById('resultEmblem') as HTMLDivElement;
const resultIcon = document.getElementById('resultIcon') as unknown as SVGSVGElement;
const resultTitle = document.getElementById('resultTitle') as HTMLHeadingElement;
const resultSubtitle = document.getElementById('resultSubtitle') as HTMLParagraphElement;
const kvBinding = document.getElementById('kvBinding') as HTMLElement;
const kvDigest = document.getElementById('kvDigest') as HTMLElement;
const kvAccount = document.getElementById('kvAccount') as HTMLElement;
const tryAnotherBtn = document.getElementById('tryAnotherBtn') as HTMLButtonElement;

// Application state
let currentStep = 1;
let connectedAccount: AccountExport | null = null;
let currentScenario: DemoScenario = 'shielded';
let currentDensity: Density = 'med';
let activeRequest: SigningRoundRequest | null = null;
let activePqPubKey: Uint8Array | undefined;
let activeEncoder: UrEncoder | null = null;
let fountainTimer: number | null = null;
let currentFrameSeq = 1;
let lastVerification: VerificationResult | null = null;
let selectedCameraId: string | null = null;
let requestStageEpoch = 0;
let wasmInitSettled = false;
const wasmReadyPromise = initWasmEngine().finally(() => {
  wasmInitSettled = true;
});

function syncCameraSelectors(devices: CameraDevice[], activeDeviceId: string | null): void {
  if (selectedCameraId && !devices.some((d) => d.deviceId === selectedCameraId)) {
    selectedCameraId = activeDeviceId ?? null;
  } else if (activeDeviceId && !selectedCameraId) {
    selectedCameraId = activeDeviceId;
  }
  const show = devices.length > 1;
  for (const select of [connectCameraSelect, verifyCameraSelect]) {
    select.hidden = !show;
    if (!show) continue;
    select.innerHTML = '';
    for (const cam of devices) {
      const opt = document.createElement('option');
      opt.value = cam.deviceId;
      opt.textContent = cam.label;
      if (cam.deviceId === (selectedCameraId ?? activeDeviceId)) {
        opt.selected = true;
      }
      select.appendChild(opt);
    }
  }
}

connectCameraSelect.addEventListener('change', () => {
  selectedCameraId = connectCameraSelect.value || null;
  void connectScanner.start(selectedCameraId);
});

verifyCameraSelect.addEventListener('change', () => {
  selectedCameraId = verifyCameraSelect.value || null;
  void verifyScanner.start(selectedCameraId);
});

const accountReassembler = new UrReassembler([UR_TYPES.ACCOUNT]);
const responseReassembler = new UrReassembler([UR_TYPES.ROUND_RESPONSE]);

function shortHex(hex: string): string {
  if (hex.length <= 12) return `0x${hex}`;
  return `0x${hex.slice(0, 4)}…${hex.slice(-4)}`;
}

function shortAddress(addr: string): string {
  if (addr.length <= 18) return addr;
  return `${addr.slice(0, 10)}…${addr.slice(-6)}`;
}

function updateEnvTag(): void {
  const net = connectedAccount ? networkLabel(connectedAccount.network) : 'Testnet';
  envTag.textContent = `${net} · Offline`;
}

// ── Webcam Scanners ──────────────────────────────────────────────────────────
const connectScanner = new WebcamQrScanner(connectVideo, {
  onStatus(status) {
    connectStatus.textContent = status;
    connectDot.classList.toggle('is-idle', status !== 'Camera ready');
  },
  onError() {
    connectDot.classList.add('is-idle');
  },
  onDevices(devices, activeId) {
    syncCameraSelectors(devices, activeId);
  },
  onCode(raw) {
    try {
      connectError.hidden = true;
      const progress = accountReassembler.receive(raw);
      if (progress.status === 'complete' && progress.payload) {
        const account = decodeAccountExportCbor(progress.payload);
        connectProgress.hidden = true;
        connectedAccount = account;
        updateEnvTag();
        setStep(2);
      } else {
        connectProgress.hidden = false;
        connectProgress.textContent = `Scanning account QR · ${progress.receivedCount}/${progress.expectedCount}`;
      }
    } catch (err) {
      accountReassembler.reset();
      connectProgress.hidden = true;
      connectError.hidden = false;
      connectError.textContent =
        err instanceof Error ? err.message : 'Not a valid Vizor Vault account QR.';
    }
  },
});

const verifyScanner = new WebcamQrScanner(verifyVideo, {
  onStatus(status) {
    verifyStatus.textContent = status;
    verifyDot.classList.toggle('is-idle', status !== 'Camera ready');
  },
  onError() {
    verifyDot.classList.add('is-idle');
  },
  onDevices(devices, activeId) {
    syncCameraSelectors(devices, activeId);
  },
  onCode(raw) {
    if (!activeRequest) return;
    try {
      verifyScanError.hidden = true;
      const progress = responseReassembler.receive(raw);
      if (progress.status === 'complete' && progress.payload) {
        const response = decodeSigningRoundResponseCbor(progress.payload);
        const result = isWasmReady()
          ? verifyLiveRoundResponse(activeRequest, response, activePqPubKey)
          : verifySigningRoundResponse(activeRequest, response);
        verifyProgress.hidden = true;
        showVerificationResult(result);
      } else {
        verifyProgress.hidden = false;
        verifyProgress.textContent = `Scanning response · ${progress.receivedCount}/${progress.expectedCount}`;
      }
    } catch (err) {
      responseReassembler.reset();
      verifyProgress.hidden = true;
      verifyScanError.hidden = false;
      verifyScanError.textContent =
        err instanceof Error ? err.message : 'Not a valid Vizor Vault response QR.';
    }
  },
});

// ── Step 2: Request QR & Fountain Animation ─────────────────────────────────
function stopFountain(): void {
  if (fountainTimer !== null) {
    window.clearInterval(fountainTimer);
    fountainTimer = null;
  }
}

function renderRequestFrame(): void {
  if (!activeEncoder) return;
  const total = activeEncoder.fragmentCount;
  const fragment = activeEncoder.fragmentAt(currentFrameSeq);
  renderQrToSvg(requestQrSvg, fragment);

  const amount = amountInput.value.trim() || '0.25';
  const poolText =
    currentScenario === 'quantum'
      ? 'Quantum-Safe'
      : currentScenario === 'wrong-net'
        ? `${connectedAccount?.network === NetworkId.Mainnet ? 'Testnet' : 'Mainnet'} Mismatch`
        : 'Orchard';

  const frameLabel =
    total === 1
      ? 'Single QR'
      : currentFrameSeq <= total
        ? `Frame ${currentFrameSeq}/${total}`
        : `Repair #${currentFrameSeq - total} (${total})`;

  qrReadout.innerHTML = `${amount} ZEC<span class="mid">·</span>${poolText}<span class="mid">·</span>${frameLabel}`;
}

function rebuildRequestStage(): void {
  const stageEpoch = ++requestStageEpoch;
  stopFountain();
  if (!connectedAccount) {
    connectedAccount = loadSampleTestnetAccount();
    updateEnvTag();
  }

  if (currentScenario === 'verify-addr') {
    qrControls.hidden = true;
    inlineEditor.classList.remove('is-open');
    editDisclosureBtn.setAttribute('aria-expanded', 'false');
    const addr =
      connectedAccount.sampleUnifiedAddress ??
      connectedAccount.derivedTransparentAddress ??
      connectedAccount.canonicalUfvk;
    renderQrToSvg(requestQrSvg, addr);
    const kind = connectedAccount.sampleUnifiedAddress
      ? 'Unified Address'
      : connectedAccount.derivedTransparentAddress
        ? 'Transparent 0/0'
        : 'Account UFVK';
    qrReadout.innerHTML = `${shortAddress(addr)}<span class="mid">·</span>${kind}`;
    scenarioNote.hidden = false;
    scenarioNote.textContent =
      'On Vizor Vault, open Check address and scan this QR to verify ownership offline.';
    scanResponseBtn.innerHTML = '<span>Continue to verify</span><span aria-hidden="true">→</span>';
    activeEncoder = null;
    return;
  }

  // Wait once for async WASM initialization before displaying a signing request
  // so we never silently swap an already-displayed QR mid-scan; if init fails,
  // leave the waiting path permanently and fall through to the fallback.
  if (!wasmInitSettled && !isWasmReady() && connectedAccount.rawCbor) {
    qrControls.hidden = false;
    qrReadout.textContent = 'Preparing request…';
    void wasmReadyPromise.then(() => {
      if (currentStep === 2 && stageEpoch === requestStageEpoch) {
        rebuildRequestStage();
      }
    });
    return;
  }

  qrControls.hidden = false;

  scanResponseBtn.innerHTML = '<span>Scan signed response</span><span aria-hidden="true">→</span>';

  if (currentScenario === 'quantum' && !connectedAccount.pqKeys) {
    scenarioNote.hidden = false;
    scenarioNote.textContent =
      'Connected account is shielded-only (no ZIP-333 PQ keys) — emitting synthetic Testnet PQ request.';
  } else if (currentScenario === 'wrong-net') {
    scenarioNote.hidden = false;
    scenarioNote.textContent =
      'Intentionally targets the opposite network so you can verify Vizor Vault’s fail-closed refusal.';
  } else {
    scenarioNote.hidden = true;
    scenarioNote.textContent = '';
  }

  activePqPubKey = undefined;
  if (isWasmReady() && connectedAccount.rawCbor) {
    try {
      if (currentScenario === 'quantum' && connectedAccount.pqKeys?.publicKeys[0]) {
        const built = buildLiveQuantumRequest({
          account: connectedAccount,
          amountZec: amountInput.value,
          memo: memoInput.value,
        });
        activeRequest = built.request;
        activePqPubKey = connectedAccount.pqKeys.publicKeys[0];
      } else if (currentScenario === 'shielded' || currentScenario === 'wrong-net') {
        const built = buildLiveOrchardRequest({
          account: connectedAccount,
          amountZec: amountInput.value,
          memo: memoInput.value,
          wrongNetwork: currentScenario === 'wrong-net',
        });
        activeRequest = built.request;
      } else {
        activeRequest = buildDemoSigningRequest({
          account: connectedAccount,
          scenario: currentScenario,
          amountZec: amountInput.value,
          memo: memoInput.value,
        });
      }
    } catch {
      activeRequest = buildDemoSigningRequest({
        account: connectedAccount,
        scenario: currentScenario,
        amountZec: amountInput.value,
        memo: memoInput.value,
      });
    }
  } else {
    activeRequest = buildDemoSigningRequest({
      account: connectedAccount,
      scenario: currentScenario,
      amountZec: amountInput.value,
      memo: memoInput.value,
    });
  }

  activeEncoder = createRequestUrEncoder(activeRequest, DENSITY_BYTES[currentDensity]);
  currentFrameSeq = 1;
  renderRequestFrame();

  if (activeEncoder.fragmentCount > 1) {
    // Cycle primary frames + 2 fountain repair frames cleanly
    const cycleMax = activeEncoder.fragmentCount + 2;
    fountainTimer = window.setInterval(() => {
      currentFrameSeq = currentFrameSeq >= cycleMax ? 1 : currentFrameSeq + 1;
      renderRequestFrame();
    }, FOUNTAIN_INTERVAL_MS);
  }
}

// ── Step 3: Verification Result ──────────────────────────────────────────────
function showVerificationResult(result: VerificationResult): void {
  verifyScanner.stop();
  lastVerification = result;
  verifyScanSubstage.hidden = true;
  verifyResultSubstage.hidden = false;

  resultEmblem.classList.toggle('is-error', !result.ok);
  if (result.ok) {
    resultIcon.innerHTML =
      '<path d="M5.5 12.5L10 17L18.5 7.5" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>';
    resultTitle.textContent = 'Signature verified';
    resultSubtitle.textContent = 'Cryptographic proof matched the exact PCZT request.';
    kvBinding.innerHTML = `<span class="kv-status-ok">Matched</span><span class="kv-mid">·</span>${shortHex(result.roundDigestHex)}`;
  } else {
    resultIcon.innerHTML =
      '<path d="M8 8L16 16M16 8L8 16" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/>';
    resultTitle.textContent = 'Verification failed';
    resultSubtitle.textContent = result.reason ?? 'Signed response did not match this request.';
    kvBinding.innerHTML = `<span class="kv-status-err">Mismatch</span><span class="kv-mid">·</span>${shortHex(result.roundDigestHex)}`;
  }

  kvDigest.textContent = `0x${result.signatureDigestHex.slice(0, 8)}…${result.signatureDigestHex.slice(-6)}`;
  const name = connectedAccount?.displayName || 'Vault 1';
  const shortId = connectedAccount
    ? bytesToHex(connectedAccount.accountCommitment).slice(0, 8)
    : result.accountShortId;
  kvAccount.innerHTML = `${name} (${shortId})<span class="kv-mid">·</span>${networkLabel(result.network)}`;
}

function showVerifyScanner(): void {
  lastVerification = null;
  responseReassembler.reset();
  verifyScanError.hidden = true;
  verifyProgress.hidden = true;
  verifyResultSubstage.hidden = true;
  verifyScanSubstage.hidden = false;
  void verifyScanner.start(selectedCameraId);
}

// ── Step Navigation ──────────────────────────────────────────────────────────
function setStep(step: number, options?: { showDemoResult?: boolean }): void {
  const next = Math.max(1, Math.min(3, step));
  currentStep = next;

  connectScanner.stop();
  verifyScanner.stop();
  stopFountain();

  stages.forEach((el, idx) => {
    el.classList.toggle('is-active', idx + 1 === currentStep);
  });
  stepButtons.forEach((btn) => {
    const s = Number(btn.dataset.step);
    btn.classList.toggle('is-active', s === currentStep);
    btn.classList.toggle('is-done', s < currentStep);
  });

  if (currentStep === 1) {
    accountReassembler.reset();
    connectError.hidden = true;
    connectProgress.hidden = true;
    void connectScanner.start(selectedCameraId);
  } else if (currentStep === 2) {
    rebuildRequestStage();
  } else if (currentStep === 3) {
    if (!connectedAccount) {
      connectedAccount = loadSampleTestnetAccount();
      updateEnvTag();
    }
    if (!activeRequest) {
      activeRequest = buildDemoSigningRequest({
        account: connectedAccount,
        scenario: currentScenario === 'verify-addr' ? 'shielded' : currentScenario,
        amountZec: amountInput.value,
        memo: memoInput.value,
      });
    }
    if (options?.showDemoResult || lastVerification) {
      const result =
        lastVerification ??
        verifySigningRoundResponse(
          activeRequest,
          buildSimulatedResponse(
            activeRequest,
            currentScenario === 'quantum' ? PoolId.QuantumSafe : PoolId.Orchard
          )
        );
      showVerificationResult(result);
    } else {
      showVerifyScanner();
    }
  }
}

// ── Event Listeners ──────────────────────────────────────────────────────────
stepButtons.forEach((btn) => {
  btn.addEventListener('click', () => setStep(Number(btn.dataset.step)));
});

document.getElementById('brandLink')?.addEventListener('click', (e) => {
  e.preventDefault();
  setStep(1);
});

useSampleBtn.addEventListener('click', () => {
  connectedAccount = loadSampleTestnetAccount();
  updateEnvTag();
  setStep(2);
});

pillButtons.forEach((btn) => {
  btn.addEventListener('click', () => {
    currentScenario = btn.dataset.scenario as DemoScenario;
    pillButtons.forEach((b) => {
      const active = b === btn;
      b.classList.toggle('is-active', active);
      b.setAttribute('aria-selected', String(active));
    });
    if (currentScenario === 'quantum') {
      amountInput.value = '0.50';
    } else if (currentScenario === 'shielded' || currentScenario === 'wrong-net') {
      amountInput.value = '0.25';
    }
    rebuildRequestStage();
  });
});

densityDots.forEach((dot) => {
  dot.addEventListener('click', () => {
    currentDensity = dot.dataset.density as Density;
    densityDots.forEach((d) => d.classList.toggle('is-active', d === dot));
    densityLabel.textContent = DENSITY_LABEL[currentDensity];
    rebuildRequestStage();
  });
});

editDisclosureBtn.addEventListener('click', () => {
  const open = inlineEditor.classList.toggle('is-open');
  editDisclosureBtn.setAttribute('aria-expanded', String(open));
});

amountInput.addEventListener('input', () => {
  if (currentStep === 2) rebuildRequestStage();
});

memoInput.addEventListener('input', () => {
  if (currentStep === 2) rebuildRequestStage();
});

scanResponseBtn.addEventListener('click', () => {
  lastVerification = null;
  setStep(3);
});

simulateVerifyBtn.addEventListener('click', () => {
  if (!activeRequest) return;
  const pool = currentScenario === 'quantum' ? PoolId.QuantumSafe : PoolId.Orchard;
  const simResp = buildSimulatedResponse(activeRequest, pool);
  showVerificationResult(verifySigningRoundResponse(activeRequest, simResp));
});

tryAnotherBtn.addEventListener('click', () => {
  lastVerification = null;
  setStep(2);
});

// Initialize from URL query parameters (?step=1|2|3&demo=verified)
const params = new URLSearchParams(window.location.search);
const initialStep = Number(params.get('step') || params.get('view') || '1');
const showDemoResult = params.get('demo') === 'verified';
setStep(initialStep, { showDemoResult });

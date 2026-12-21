import './style.css';
import {
  AccountExport,
  MessageKind,
  NetworkId,
  PoolId,
  QrFrameEncoder,
  QrFrameReassembler,
  SigningRoundRequest,
  VerificationResult,
  bytesToHex,
  createRequestFrameEncoder,
  decodeAccountExportProtobuf,
  decodeSigningRoundResponseProtobuf,
  networkLabel,
  verifySigningRoundResponse,
} from './protocol/protocol';
import {
  DemoScenario,
  buildDemoSigningRequest,
  buildSimulatedResponse,
  loadSampleTestnetAccount,
} from './protocol/sample';
import { renderQrToSvg } from './qr/render';
import { CameraDevice, WebcamQrScanner } from './qr/scanner';
import {
  buildLiveOrchardRequest,
  deriveReceiveAddress,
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

const FOUNTAIN_INTERVAL_MS = 280;

// DOM references
const envTag = document.getElementById('envTag') as HTMLDivElement;
const stepButtons = Array.from(document.querySelectorAll<HTMLButtonElement>('.step-btn'));
const stages = [1, 2, 3].map((n) => document.getElementById(`stage-${n}`) as HTMLElement);

// Step 1
const connectVideo = document.getElementById('connectVideo') as HTMLVideoElement;
const connectDot = document.getElementById('connectDot') as HTMLSpanElement;
const connectStatus = document.getElementById('connectStatus') as HTMLSpanElement;
const connectCameraWrap = document.getElementById('connectCameraWrap') as HTMLDivElement;
const connectCameraSelect = document.getElementById('connectCameraSelect') as HTMLSelectElement;
const connectProgress = document.getElementById('connectProgress') as HTMLDivElement;
const connectError = document.getElementById('connectError') as HTMLParagraphElement;
const useSampleBtn = document.getElementById('useSampleBtn') as HTMLButtonElement;

// Step 2
const connectedAccountMeta = document.getElementById('connectedAccountMeta') as HTMLSpanElement;
const switchAccountBtn = document.getElementById('switchAccountBtn') as HTMLButtonElement;
const pillButtons = Array.from(document.querySelectorAll<HTMLButtonElement>('.pill-btn'));
const stepInstruction = document.getElementById('stepInstruction') as HTMLParagraphElement;
const stageGuardCard = document.getElementById('stageGuardCard') as HTMLDivElement;
const guardTitle = document.getElementById('guardTitle') as HTMLHeadingElement;
const guardBody = document.getElementById('guardBody') as HTMLParagraphElement;
const guardSwitchBtn = document.getElementById('guardSwitchBtn') as HTMLButtonElement;
const guardBackBtn = document.getElementById('guardBackBtn') as HTMLButtonElement;
const qrPlate = document.getElementById('qrPlate') as HTMLDivElement;
const requestQrSvg = document.getElementById('requestQr') as unknown as SVGSVGElement;
const qrReadout = document.getElementById('qrReadout') as HTMLDivElement;
const qrControls = document.getElementById('qrControls') as HTMLDivElement;
const editDisclosureBtn = document.getElementById('editDisclosureBtn') as HTMLButtonElement;
const inlineEditor = document.getElementById('inlineEditor') as HTMLDivElement;
const amountInput = document.getElementById('amountInput') as HTMLInputElement;
const memoInput = document.getElementById('memoInput') as HTMLInputElement;
const densityButtons = Array.from(document.querySelectorAll<HTMLButtonElement>('.density-btn'));
const scanResponseBtn = document.getElementById('scanResponseBtn') as HTMLButtonElement;

// Step 3
const verifyScanSubstage = document.getElementById('verifyScanSubstage') as HTMLDivElement;
const verifyResultSubstage = document.getElementById('verifyResultSubstage') as HTMLDivElement;
const verifyContextMeta = document.getElementById('verifyContextMeta') as HTMLSpanElement;
const backToRequestBtn = document.getElementById('backToRequestBtn') as HTMLButtonElement;
const verifyVideo = document.getElementById('verifyVideo') as HTMLVideoElement;
const verifyDot = document.getElementById('verifyDot') as HTMLSpanElement;
const verifyStatus = document.getElementById('verifyStatus') as HTMLSpanElement;
const verifyCameraWrap = document.getElementById('verifyCameraWrap') as HTMLDivElement;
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
let activeEncoder: QrFrameEncoder | null = null;
let fountainTimer: number | null = null;
let currentFrameSeq = 1;
let lastVerification: VerificationResult | null = null;
let selectedCameraId: string | null = null;
let requestStageEpoch = 0;
let wasmInitSettled = false;
const wasmReadyPromise = initWasmEngine().finally(() => {
  wasmInitSettled = true;
});

function shortHex(hex: string): string {
  if (hex.length <= 12) return `0x${hex}`;
  return `0x${hex.slice(0, 4)}…${hex.slice(-4)}`;
}

function shortAccountId(commitment: Uint8Array): string {
  const hex = bytesToHex(commitment).slice(0, 8);
  return `${hex.slice(0, 4)} ${hex.slice(4, 8)}`;
}

function shortAddress(addr: string): string {
  if (addr.length <= 18) return addr;
  return `${addr.slice(0, 10)}…${addr.slice(-6)}`;
}

function escapeHtml(text: string): string {
  return text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
}

function updateEnvTag(): void {
  const net = connectedAccount ? networkLabel(connectedAccount.network) : 'Testnet';
  envTag.textContent = `${net} · Offline`;
}

function canEnterStep(step: number): boolean {
  if (step === 1) return true;
  if (!connectedAccount) return false;
  if (step === 2) return true;
  if (step === 3) {
    if (lastVerification) return true;
    if (currentScenario === 'verify-addr' || currentScenario === 'wrong-net') return false;
    if (currentScenario === 'quantum' && !connectedAccount.pqKeys) return false;
    return activeRequest !== null;
  }
  return false;
}

function syncStepperState(): void {
  stepButtons.forEach((btn) => {
    const s = Number(btn.dataset.step);
    const allowed = canEnterStep(s);
    btn.disabled = !allowed;
    btn.classList.toggle('is-locked', !allowed);
    btn.classList.toggle('is-active', s === currentStep);
    btn.classList.toggle('is-done', allowed && s < currentStep);
  });
}

function syncCameraSelectors(devices: CameraDevice[], activeDeviceId: string | null): void {
  if (selectedCameraId && !devices.some((d) => d.deviceId === selectedCameraId)) {
    selectedCameraId = activeDeviceId ?? null;
  } else if (activeDeviceId && !selectedCameraId) {
    selectedCameraId = activeDeviceId;
  }
  // Always show camera pill whenever at least 1 camera is enumerated so users
  // see the active camera immediately and can switch to Continuity Camera.
  const show = devices.length >= 1;
  const pairs: Array<[HTMLDivElement, HTMLSelectElement]> = [
    [connectCameraWrap, connectCameraSelect],
    [verifyCameraWrap, verifyCameraSelect],
  ];
  for (const [wrap, select] of pairs) {
    wrap.hidden = !show;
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

const accountReassembler = new QrFrameReassembler([MessageKind.Account]);
const responseReassembler = new QrFrameReassembler([MessageKind.RoundResponse]);

// ── Webcam Scanners ──────────────────────────────────────────────────────────
const connectScanner = new WebcamQrScanner(connectVideo, {
  onStatus(status) {
    connectStatus.textContent = status;
    connectDot.classList.toggle('is-idle', status !== 'Camera ready');
    if (status === 'Camera ready') {
      connectError.hidden = true;
    }
  },
  onError(message) {
    connectDot.classList.add('is-idle');
    connectError.hidden = false;
    connectError.innerHTML = `${escapeHtml(`Camera error: ${message}`)} <button type="button" class="text-link" id="retryConnectCamBtn">Retry camera</button>`;
    document.getElementById('retryConnectCamBtn')?.addEventListener('click', () => {
      connectError.hidden = true;
      void connectScanner.start(selectedCameraId);
    });
  },
  onDevices(devices, activeId) {
    syncCameraSelectors(devices, activeId);
  },
  onFrame(raw) {
    try {
      connectError.hidden = true;
      const progress = accountReassembler.receive(raw);
      if (progress.status === 'complete' && progress.payload) {
        const account = decodeAccountExportProtobuf(progress.payload);
        connectProgress.hidden = true;
        connectedAccount = account;
        activeRequest = null;
        lastVerification = null;
        updateEnvTag();
        setStep(2);
      } else {
        connectProgress.hidden = false;
        connectProgress.textContent = `Scanning account QR · ${progress.received}/${progress.expected}`;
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
    if (status === 'Camera ready') {
      verifyScanError.hidden = true;
    }
  },
  onError(message) {
    verifyDot.classList.add('is-idle');
    verifyScanError.hidden = false;
    verifyScanError.innerHTML = `${escapeHtml(`Camera error: ${message}`)} <button type="button" class="text-link" id="retryVerifyCamBtn">Retry camera</button>`;
    document.getElementById('retryVerifyCamBtn')?.addEventListener('click', () => {
      verifyScanError.hidden = true;
      void verifyScanner.start(selectedCameraId);
    });
  },
  onDevices(devices, activeId) {
    syncCameraSelectors(devices, activeId);
  },
  onFrame(raw) {
    if (!activeRequest) return;
    try {
      verifyScanError.hidden = true;
      const progress = responseReassembler.receive(raw);
      if (progress.status === 'complete' && progress.payload) {
        const response = decodeSigningRoundResponseProtobuf(progress.payload);
        const result = isWasmReady()
          ? verifyLiveRoundResponse(activeRequest, response, activePqPubKey)
          : verifySigningRoundResponse(activeRequest, response);
        verifyProgress.hidden = true;
        showVerificationResult(result);
      } else {
        verifyProgress.hidden = false;
        verifyProgress.textContent = `Scanning response · ${progress.received}/${progress.expected}`;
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

// ── Step 2: Connected Account Bar, Guard & Request QR ───────────────────────
function renderConnectedAccountBar(): void {
  if (!connectedAccount) return;
  const name = escapeHtml(connectedAccount.displayName || 'Vault 1');
  const shortId = shortAccountId(connectedAccount.accountCommitment);
  const net = networkLabel(connectedAccount.network);
  const mode = connectedAccount.pqKeys ? 'Quantum-Safe' : 'Shielded only';
  const sampleTag = connectedAccount.isSample
    ? '<span class="context-sep">·</span><span>Sample Testnet</span>'
    : '';
  connectedAccountMeta.innerHTML =
    `<span class="context-name">${name}</span>` +
    `<span class="context-sep">·</span>` +
    `<span class="context-mono">${shortId}</span>` +
    `<span class="context-sep">·</span>` +
    `<span>${net}</span>` +
    `<span class="context-sep">·</span>` +
    `<span>${mode}</span>` +
    sampleTag;
}

function renderVerifyContextBar(): void {
  if (!activeRequest) return;
  const amount = escapeHtml(amountInput.value.trim() || '0.25');
  const poolText = currentScenario === 'quantum' ? 'Quantum-Safe' : 'Orchard';
  const digest = shortHex(bytesToHex(activeRequest.roundDigest));
  verifyContextMeta.innerHTML =
    `<span>Verifying:</span>` +
    `<span class="context-name">${amount} ZEC</span>` +
    `<span class="context-sep">·</span>` +
    `<span>${poolText}</span>` +
    `<span class="context-sep">·</span>` +
    `<span class="context-mono">${digest}</span>`;
}

function showStageGuard(title: string, body: string): void {
  stopFountain();
  activeRequest = null;
  activePqPubKey = undefined;
  activeEncoder = null;
  stepInstruction.hidden = true;
  qrPlate.hidden = true;
  qrReadout.hidden = true;
  qrControls.hidden = true;
  inlineEditor.classList.remove('is-open');
  editDisclosureBtn.setAttribute('aria-expanded', 'false');
  scanResponseBtn.hidden = true;
  guardTitle.textContent = title;
  guardBody.textContent = body;
  stageGuardCard.hidden = false;
  syncStepperState();
}

function hideStageGuard(): void {
  stageGuardCard.hidden = true;
  stepInstruction.hidden = false;
  qrPlate.hidden = false;
  qrReadout.hidden = false;
}

function stopFountain(): void {
  if (fountainTimer !== null) {
    window.clearInterval(fountainTimer);
    fountainTimer = null;
  }
}

function renderRequestFrame(): void {
  if (!activeEncoder) return;
  const total = activeEncoder.fragmentCount;
  const fragment = activeEncoder.frameWithSequence(currentFrameSeq);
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

  qrReadout.innerHTML = `${escapeHtml(amount)} ZEC<span class="mid">·</span>${poolText}<span class="mid">·</span>${frameLabel}`;
}

function selectScenario(scenario: DemoScenario): void {
  currentScenario = scenario;
  pillButtons.forEach((b) => {
    const active = b.dataset.scenario === scenario;
    b.classList.toggle('is-active', active);
    b.setAttribute('aria-selected', String(active));
  });
  if (currentScenario === 'quantum') {
    amountInput.value = '0.50';
  } else if (currentScenario === 'shielded' || currentScenario === 'wrong-net') {
    amountInput.value = '0.25';
  }
  rebuildRequestStage();
}

function rebuildRequestStage(): void {
  const stageEpoch = ++requestStageEpoch;
  stopFountain();

  if (!connectedAccount) {
    setStep(1);
    return;
  }

  renderConnectedAccountBar();

  // Quantum-Safe guard when connected account has no ZIP-333 PQ keys
  if (currentScenario === 'quantum' && !connectedAccount.pqKeys) {
    showStageGuard(
      'Quantum-Safe key required',
      'The connected account is Shielded-only. Export a Quantum-Safe QR in Vizor Vault and reconnect to test this scenario.'
    );
    return;
  }

  hideStageGuard();

  // Wait once for async WASM initialization before displaying a request or address
  // so we never silently swap an already-displayed QR mid-scan.
  if (!wasmInitSettled && !isWasmReady() && connectedAccount.rawProtobuf) {
    activeRequest = null;
    qrControls.hidden = false;
    scanResponseBtn.hidden = currentScenario === 'wrong-net' || currentScenario === 'verify-addr';
    qrReadout.textContent = 'Preparing request…';
    stepInstruction.textContent = 'Initializing offline signing engine…';
    syncStepperState();
    void wasmReadyPromise.then(() => {
      if (currentStep === 2 && stageEpoch === requestStageEpoch) {
        rebuildRequestStage();
      }
    });
    return;
  }

  if (currentScenario === 'verify-addr') {
    activeRequest = null;
    activePqPubKey = undefined;
    activeEncoder = null;
    qrControls.hidden = true;
    inlineEditor.classList.remove('is-open');
    editDisclosureBtn.setAttribute('aria-expanded', 'false');
    scanResponseBtn.hidden = true;

    let addr: string;
    try {
      addr = connectedAccount.sampleUnifiedAddress ?? deriveReceiveAddress(connectedAccount);
    } catch {
      showStageGuard('Unable to derive address', 'Reload the page and reconnect your account.');
      return;
    }
    renderQrToSvg(requestQrSvg, addr);
    qrReadout.innerHTML = `${shortAddress(addr)}<span class="mid">·</span>Unified Address`;
    stepInstruction.innerHTML =
      'On iPhone, open <strong>My address → Check address</strong> and scan this QR to verify ownership.';
    syncStepperState();
    return;
  }

  const amount = escapeHtml(amountInput.value.trim() || '0.25');
  qrControls.hidden = false;

  if (currentScenario === 'wrong-net') {
    stepInstruction.innerHTML =
      'On iPhone, tap <strong>Scan</strong> — Vizor Vault must refuse this opposite-network request.';
    scanResponseBtn.hidden = true;
  } else {
    stepInstruction.innerHTML = `On iPhone, tap <strong>Scan</strong>, review <strong>${amount} ZEC</strong>, and approve — then scan the signed response below.`;
    scanResponseBtn.hidden = false;
  }

  activePqPubKey = undefined;
  if (isWasmReady() && connectedAccount.rawProtobuf) {
    try {
      if (currentScenario === 'quantum' && connectedAccount.pqKeys?.publicKeys[0]) {
        const built = buildLiveQuantumRequest({
          account: connectedAccount,
          amountZec: amountInput.value,
          memo: memoInput.value,
        });
        activeRequest = built.request;
        activePqPubKey = connectedAccount.pqKeys.publicKeys[0];
      } else {
        const built = buildLiveOrchardRequest({
          account: connectedAccount,
          amountZec: amountInput.value,
          memo: memoInput.value,
          wrongNetwork: currentScenario === 'wrong-net',
        });
        activeRequest = built.request;
      }
    } catch (err) {
      if (!connectedAccount.isSample) {
        showStageGuard(
          'Unable to build live request',
          err instanceof Error
            ? err.message
            : 'The offline WASM engine could not construct a PCZT for this account.'
        );
        return;
      }
      activeRequest = buildDemoSigningRequest({
        account: connectedAccount,
        scenario: currentScenario,
        amountZec: amountInput.value,
        memo: memoInput.value,
      });
    }
  } else if (connectedAccount.isSample) {
    activeRequest = buildDemoSigningRequest({
      account: connectedAccount,
      scenario: currentScenario,
      amountZec: amountInput.value,
      memo: memoInput.value,
    });
  } else {
    showStageGuard(
      'Offline signing engine unavailable',
      'The WASM engine failed to initialize for your scanned account. Reload the page and reconnect to generate a live PCZT.'
    );
    return;
  }

  activeEncoder = createRequestFrameEncoder(activeRequest, DENSITY_BYTES[currentDensity]);
  currentFrameSeq = 1;
  renderRequestFrame();
  syncStepperState();

  if (activeEncoder.fragmentCount > 1) {
    const cycleMax = activeEncoder.maxSequence;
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
  const name = escapeHtml(connectedAccount?.displayName || 'Vault 1');
  const shortId = connectedAccount
    ? bytesToHex(connectedAccount.accountCommitment).slice(0, 8)
    : result.accountShortId;
  kvAccount.innerHTML = `${name} (${shortId})<span class="kv-mid">·</span>${networkLabel(result.network)}`;
  syncStepperState();
}

function showVerifyScanner(): void {
  lastVerification = null;
  responseReassembler.reset();
  verifyScanError.hidden = true;
  verifyProgress.hidden = true;
  verifyResultSubstage.hidden = true;
  verifyScanSubstage.hidden = false;
  renderVerifyContextBar();
  void verifyScanner.start(selectedCameraId);
}

// ── Step Navigation ──────────────────────────────────────────────────────────
function switchAccount(): void {
  connectedAccount = null;
  activeRequest = null;
  activePqPubKey = undefined;
  activeEncoder = null;
  lastVerification = null;
  updateEnvTag();
  setStep(1);
}

function setStep(step: number, options?: { showDemoResult?: boolean }): void {
  const requested = Math.max(1, Math.min(3, step));
  const next = canEnterStep(requested) ? requested : 1;
  currentStep = next;

  connectScanner.stop();
  verifyScanner.stop();
  stopFountain();

  stages.forEach((el, idx) => {
    el.classList.toggle('is-active', idx + 1 === currentStep);
  });
  syncStepperState();

  if (currentStep === 1) {
    accountReassembler.reset();
    connectError.hidden = true;
    connectProgress.hidden = true;
    void connectScanner.start(selectedCameraId);
  } else if (currentStep === 2) {
    rebuildRequestStage();
  } else if (currentStep === 3) {
    if (!activeRequest && !lastVerification) {
      setStep(2);
      return;
    }
    if (options?.showDemoResult || lastVerification) {
      const result =
        lastVerification ??
        verifySigningRoundResponse(
          activeRequest!,
          buildSimulatedResponse(
            activeRequest!,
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
  btn.addEventListener('click', () => {
    const s = Number(btn.dataset.step);
    if (canEnterStep(s)) setStep(s);
  });
});

document.getElementById('brandLink')?.addEventListener('click', (e) => {
  e.preventDefault();
  setStep(1);
});

useSampleBtn.addEventListener('click', () => {
  connectedAccount = loadSampleTestnetAccount();
  activeRequest = null;
  lastVerification = null;
  updateEnvTag();
  setStep(2);
});

switchAccountBtn.addEventListener('click', switchAccount);
guardSwitchBtn.addEventListener('click', switchAccount);
guardBackBtn.addEventListener('click', () => selectScenario('shielded'));

pillButtons.forEach((btn) => {
  btn.addEventListener('click', () => {
    selectScenario(btn.dataset.scenario as DemoScenario);
  });
});

densityButtons.forEach((btn) => {
  btn.addEventListener('click', () => {
    currentDensity = btn.dataset.density as Density;
    densityButtons.forEach((b) => b.classList.toggle('is-active', b === btn));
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
  if (!canEnterStep(3)) return;
  lastVerification = null;
  setStep(3);
});

backToRequestBtn.addEventListener('click', () => {
  lastVerification = null;
  setStep(2);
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

// Always start at Step 1 (zero silent sample auto-load).
// Only `?demo=verified` explicitly opts into the simulated result preview.
const params = new URLSearchParams(window.location.search);
if (params.get('demo') === 'verified') {
  connectedAccount = loadSampleTestnetAccount();
  updateEnvTag();
  activeRequest = buildDemoSigningRequest({
    account: connectedAccount,
    scenario: 'shielded',
    amountZec: amountInput.value,
    memo: memoInput.value,
  });
  setStep(3, { showDemoResult: true });
} else {
  setStep(1);
}

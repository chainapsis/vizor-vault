import './style.css';
import {
  AccountExport,
  AmountValidationError,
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
  describeVerificationOutcome,
  formatZatoshisAsZec,
  hasVerifiedPqKeys,
  networkLabel,
  verifySigningRoundResponse,
  zecStringToZatoshis,
} from './protocol/protocol';
import {
  DemoScenario,
  buildDemoSigningRequest,
  buildSimulatedResponse,
  loadSampleTestnetAccount,
} from './protocol/sample';
import { renderQrToSvg } from './qr/render';
import { CameraDevice, QrScannerCallbacks, WebcamQrScanner } from './qr/scanner';
import {
  buildLiveOrchardRequest,
  buildLiveQuantumRequest,
  deriveReceiveAddress,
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

export interface CachedVerification {
  result: VerificationResult;
  accountCommitmentHex: string;
  scenario: DemoScenario;
  roundDigestHex: string;
}

export function resolveCommittedCameraId(
  devices: readonly CameraDevice[],
  committedCameraId: string | null,
  activeDeviceId: string | null
): string | null {
  const hasDevice = (id: string | null | undefined): id is string =>
    Boolean(id && devices.some((d) => d.deviceId === id));
  if (hasDevice(activeDeviceId)) {
    return activeDeviceId;
  }
  if (hasDevice(committedCameraId)) {
    return committedCameraId;
  }
  return null;
}

export function chooseSelectedCameraId(
  devices: readonly CameraDevice[],
  currentSelectedId: string | null,
  activeDeviceId: string | null
): string | null {
  return (
    resolveCommittedCameraId(devices, currentSelectedId, activeDeviceId) ??
    devices.find((d) => Boolean(d.deviceId))?.deviceId ??
    null
  );
}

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

export interface CompanionAppOptions {
  doc?: Document;
  search?: string;
  wasmReadyOverride?: () => boolean;
  wasmInitPromise?: Promise<unknown>;
  renderQr?: (svg: SVGSVGElement, data: Uint8Array | string) => void;
  createScanner?: (videoEl: HTMLVideoElement, callbacks: QrScannerCallbacks) => WebcamQrScanner;
}

export interface CompanionAppController {
  getStep: () => number;
  getScenario: () => DemoScenario;
  getConnectedAccount: () => AccountExport | null;
  getActiveRequest: () => SigningRoundRequest | null;
  getLastVerification: () => CachedVerification | null;
  canEnterStep: (step: number) => boolean;
  setStep: (step: number, options?: { showDemoResult?: boolean }) => void;
  selectScenario: (scenario: DemoScenario) => void;
  setConnectedAccountForTest: (account: AccountExport | null) => void;
  connectCallbacks: QrScannerCallbacks;
  verifyCallbacks: QrScannerCallbacks;
  destroy: () => void;
}

export function mountCompanionApp(opts?: CompanionAppOptions): CompanionAppController {
  const doc = opts?.doc ?? document;
  const search = opts?.search ?? (typeof window !== 'undefined' ? (window.location?.search ?? '') : '');
  const checkWasmReady = opts?.wasmReadyOverride ?? isWasmReady;
  const renderQr = opts?.renderQr ?? renderQrToSvg;

  // DOM references
  const envTag = doc.getElementById('envTag') as HTMLDivElement;
  const stepButtons = Array.from(doc.querySelectorAll<HTMLButtonElement>('.step-btn'));
  const stages = [1, 2, 3].map((n) => doc.getElementById(`stage-${n}`) as HTMLElement);

  // Step 1
  const connectVideo = doc.getElementById('connectVideo') as HTMLVideoElement;
  const connectDot = doc.getElementById('connectDot') as HTMLSpanElement;
  const connectStatus = doc.getElementById('connectStatus') as HTMLSpanElement;
  const connectCameraWrap = doc.getElementById('connectCameraWrap') as HTMLDivElement;
  const connectCameraSelect = doc.getElementById('connectCameraSelect') as HTMLSelectElement;
  const connectProgress = doc.getElementById('connectProgress') as HTMLDivElement;
  const connectError = doc.getElementById('connectError') as HTMLParagraphElement;
  const useSampleBtn = doc.getElementById('useSampleBtn') as HTMLButtonElement;

  // Step 2
  const connectedAccountMeta = doc.getElementById('connectedAccountMeta') as HTMLSpanElement;
  const switchAccountBtn = doc.getElementById('switchAccountBtn') as HTMLButtonElement;
  const pillButtons = Array.from(doc.querySelectorAll<HTMLButtonElement>('.pill-btn'));
  const stepInstruction = doc.getElementById('stepInstruction') as HTMLParagraphElement;
  const stageGuardCard = doc.getElementById('stageGuardCard') as HTMLDivElement;
  const guardTitle = doc.getElementById('guardTitle') as HTMLHeadingElement;
  const guardBody = doc.getElementById('guardBody') as HTMLParagraphElement;
  const guardSwitchBtn = doc.getElementById('guardSwitchBtn') as HTMLButtonElement;
  const guardBackBtn = doc.getElementById('guardBackBtn') as HTMLButtonElement;
  const qrPlate = doc.getElementById('qrPlate') as HTMLDivElement;
  const requestQrSvg = doc.getElementById('requestQr') as unknown as SVGSVGElement;
  const qrReadout = doc.getElementById('qrReadout') as HTMLDivElement;
  const qrControls = doc.getElementById('qrControls') as HTMLDivElement;
  const editDisclosureBtn = doc.getElementById('editDisclosureBtn') as HTMLButtonElement;
  const inlineEditor = doc.getElementById('inlineEditor') as HTMLDivElement;
  const amountInput = doc.getElementById('amountInput') as HTMLInputElement;
  const memoInput = doc.getElementById('memoInput') as HTMLInputElement;
  const requestError = doc.getElementById('requestError') as HTMLParagraphElement | null;
  const densityButtons = Array.from(doc.querySelectorAll<HTMLButtonElement>('.density-btn'));
  const scanResponseBtn = doc.getElementById('scanResponseBtn') as HTMLButtonElement;

  // Step 3
  const verifyScanSubstage = doc.getElementById('verifyScanSubstage') as HTMLDivElement;
  const verifyResultSubstage = doc.getElementById('verifyResultSubstage') as HTMLDivElement;
  const verifyContextMeta = doc.getElementById('verifyContextMeta') as HTMLSpanElement;
  const backToRequestBtn = doc.getElementById('backToRequestBtn') as HTMLButtonElement;
  const verifyVideo = doc.getElementById('verifyVideo') as HTMLVideoElement;
  const verifyDot = doc.getElementById('verifyDot') as HTMLSpanElement;
  const verifyStatus = doc.getElementById('verifyStatus') as HTMLSpanElement;
  const verifyCameraWrap = doc.getElementById('verifyCameraWrap') as HTMLDivElement;
  const verifyCameraSelect = doc.getElementById('verifyCameraSelect') as HTMLSelectElement;
  const verifyProgress = doc.getElementById('verifyProgress') as HTMLDivElement;
  const verifyScanError = doc.getElementById('verifyScanError') as HTMLParagraphElement;
  const simulateVerifyBtn = doc.getElementById('simulateVerifyBtn') as HTMLButtonElement;
  const resultEmblem = doc.getElementById('resultEmblem') as HTMLDivElement;
  const resultIcon = doc.getElementById('resultIcon') as unknown as SVGSVGElement;
  const resultTitle = doc.getElementById('resultTitle') as HTMLHeadingElement;
  const resultSubtitle = doc.getElementById('resultSubtitle') as HTMLParagraphElement;
  const resultFootnote = doc.getElementById('resultFootnote') as HTMLParagraphElement | null;
  const kvBinding = doc.getElementById('kvBinding') as HTMLElement;
  const kvDigest = doc.getElementById('kvDigest') as HTMLElement;
  const kvAccount = doc.getElementById('kvAccount') as HTMLElement;
  const tryAnotherBtn = doc.getElementById('tryAnotherBtn') as HTMLButtonElement;

  // Application state
  let currentStep = 1;
  let connectedAccount: AccountExport | null = null;
  let currentScenario: DemoScenario = 'shielded';
  let currentDensity: Density = 'med';
  let activeRequest: SigningRoundRequest | null = null;
  let activeAmountDisplay = '0.25';
  let activePqPubKey: Uint8Array | undefined;
  let activeEncoder: QrFrameEncoder | null = null;
  let fountainTimer: ReturnType<typeof setInterval> | null = null;
  let currentFrameSeq = 1;
  let lastVerification: CachedVerification | null = null;
  let selectedCameraId: string | null = null;
  let requestStageEpoch = 0;
  let wasmInitSettled = Boolean(opts?.wasmReadyOverride);
  const wasmReadyPromise = (opts?.wasmInitPromise ?? initWasmEngine()).finally(() => {
    wasmInitSettled = true;
  });

  function updateEnvTag(): void {
    const net = connectedAccount ? networkLabel(connectedAccount.network) : 'Testnet';
    envTag.textContent = `${net} · Offline`;
  }

  function clearVerificationCache(): void {
    lastVerification = null;
  }

  function getValidCachedVerification(): VerificationResult | null {
    if (!lastVerification || !connectedAccount || !activeRequest) return null;
    if (currentScenario === 'verify-addr' || currentScenario === 'wrong-net') return null;
    if (currentScenario === 'quantum' && !hasVerifiedPqKeys(connectedAccount)) return null;
    if (
      lastVerification.accountCommitmentHex !== bytesToHex(connectedAccount.accountCommitment) ||
      lastVerification.scenario !== currentScenario ||
      lastVerification.roundDigestHex !== bytesToHex(activeRequest.roundDigest)
    ) {
      return null;
    }
    return lastVerification.result;
  }

  function canEnterStep(step: number): boolean {
    if (step === 1) return true;
    if (!connectedAccount) return false;
    if (step === 2) return true;
    if (step === 3) {
      if (currentScenario === 'verify-addr' || currentScenario === 'wrong-net') return false;
      if (currentScenario === 'quantum' && !hasVerifiedPqKeys(connectedAccount)) return false;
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
    selectedCameraId = resolveCommittedCameraId(devices, selectedCameraId, activeDeviceId);
    const displayedCameraId = chooseSelectedCameraId(devices, selectedCameraId, activeDeviceId);
    const show = devices.length >= 1;
    const pairs: Array<[HTMLDivElement, HTMLSelectElement]> = [
      [connectCameraWrap, connectCameraSelect],
      [verifyCameraWrap, verifyCameraSelect],
    ];
    for (const [wrap, select] of pairs) {
      wrap.hidden = !show;
      select.innerHTML = '';
      if (!show) continue;
      for (const cam of devices) {
        const opt = doc.createElement('option');
        opt.value = cam.deviceId;
        opt.textContent = cam.label;
        if (displayedCameraId !== null && cam.deviceId === displayedCameraId) {
          opt.selected = true;
        }
        select.appendChild(opt);
      }
      if (displayedCameraId !== null) {
        select.value = displayedCameraId;
      }
    }
  }

  const accountReassembler = new QrFrameReassembler([MessageKind.Account]);
  const responseReassembler = new QrFrameReassembler([MessageKind.RoundResponse]);

  const connectCallbacks: QrScannerCallbacks = {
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
      doc.getElementById('retryConnectCamBtn')?.addEventListener('click', () => {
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
          clearVerificationCache();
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
  };

  const verifyCallbacks: QrScannerCallbacks = {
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
      doc.getElementById('retryVerifyCamBtn')?.addEventListener('click', () => {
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
          const pendingBonsai = currentScenario === 'quantum';
          const response = decodeSigningRoundResponseProtobuf(progress.payload, {
            pendingBonsai,
          });
          const result = checkWasmReady()
            ? verifyLiveRoundResponse(activeRequest, response, activePqPubKey)
            : verifySigningRoundResponse(activeRequest, response, { simulated: false });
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
  };

  const makeScanner =
    opts?.createScanner ?? ((el: HTMLVideoElement, cb: QrScannerCallbacks) => new WebcamQrScanner(el, cb));
  const connectScanner = makeScanner(connectVideo, connectCallbacks);
  const verifyScanner = makeScanner(verifyVideo, verifyCallbacks);

  connectCameraSelect.addEventListener('change', () => {
    selectedCameraId = connectCameraSelect.value || null;
    void connectScanner.start(selectedCameraId);
  });

  verifyCameraSelect.addEventListener('change', () => {
    selectedCameraId = verifyCameraSelect.value || null;
    void verifyScanner.start(selectedCameraId);
  });

  // ── Step 2: Connected Account Bar, Guard & Request QR ───────────────────────
  function renderConnectedAccountBar(): void {
    if (!connectedAccount) return;
    const name = escapeHtml(connectedAccount.displayName || 'Vault 1');
    const shortId = shortAccountId(connectedAccount.accountCommitment);
    const net = networkLabel(connectedAccount.network);
    const mode = hasVerifiedPqKeys(connectedAccount)
      ? 'Quantum-Safe'
      : connectedAccount.pqKeys
        ? 'Shielded only (PQ unverified)'
        : 'Shielded only';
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
    const amount = escapeHtml(activeAmountDisplay);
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

  function clearAmountError(): void {
    amountInput.removeAttribute('aria-invalid');
    if (requestError) {
      requestError.hidden = true;
      requestError.textContent = '';
    }
  }

  function showAmountValidationError(message: string): void {
    stopFountain();
    clearVerificationCache();
    activeRequest = null;
    activePqPubKey = undefined;
    activeEncoder = null;
    stageGuardCard.hidden = true;
    stepInstruction.hidden = false;
    stepInstruction.textContent = 'Enter a valid ZEC amount to generate a signing request QR.';
    qrPlate.hidden = true;
    requestQrSvg.innerHTML = '';
    qrReadout.hidden = true;
    qrControls.hidden = false;
    inlineEditor.classList.add('is-open');
    editDisclosureBtn.setAttribute('aria-expanded', 'true');
    amountInput.setAttribute('aria-invalid', 'true');
    if (requestError) {
      requestError.hidden = false;
      requestError.textContent = message;
    }
    scanResponseBtn.hidden = true;
    syncStepperState();
  }

  function showStageGuard(title: string, body: string): void {
    stopFountain();
    clearVerificationCache();
    clearAmountError();
    activeRequest = null;
    activePqPubKey = undefined;
    activeEncoder = null;
    stepInstruction.hidden = true;
    qrPlate.hidden = true;
    requestQrSvg.innerHTML = '';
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
      clearInterval(fountainTimer);
      fountainTimer = null;
    }
  }

  function renderRequestFrame(): void {
    if (!activeEncoder) return;
    const total = activeEncoder.fragmentCount;
    const fragment = activeEncoder.frameWithSequence(currentFrameSeq);
    renderQr(requestQrSvg, fragment);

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

    qrReadout.innerHTML = `${escapeHtml(activeAmountDisplay)} ZEC<span class="mid">·</span>${poolText}<span class="mid">·</span>${frameLabel}`;
  }

  function selectScenario(scenario: DemoScenario): void {
    clearVerificationCache();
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
    clearVerificationCache();

    if (!connectedAccount) {
      setStep(1);
      return;
    }

    renderConnectedAccountBar();

    // Quantum-Safe guard requires BOTH PQ keys and a verified transparent ECDSA binding signature.
    if (currentScenario === 'quantum' && !hasVerifiedPqKeys(connectedAccount)) {
      if (connectedAccount.pqKeys) {
        showStageGuard(
          'Unverified Quantum-Safe key',
          'The connected account carries Quantum-Safe keys without a verified transparent binding signature. Export a valid Quantum-Safe QR in Vizor Vault and reconnect.'
        );
      } else {
        showStageGuard(
          'Quantum-Safe key required',
          'The connected account is Shielded-only. Export a Quantum-Safe QR in Vizor Vault and reconnect to test this scenario.'
        );
      }
      return;
    }

    clearAmountError();
    hideStageGuard();

    // Wait once for async WASM initialization before displaying a request or address
    // so we never silently swap an already-displayed QR mid-scan.
    if (!wasmInitSettled && !checkWasmReady() && connectedAccount.rawProtobuf) {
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
      renderQr(requestQrSvg, addr);
      qrReadout.innerHTML = `${escapeHtml(shortAddress(addr))}<span class="mid">·</span>Unified Address`;
      stepInstruction.innerHTML =
        'On iPhone, open <strong>My address → Check address</strong> and scan this QR to verify ownership.';
      syncStepperState();
      return;
    }

    // Strictly validate ZEC amount before building any live or sample signing request.
    let amountZat: bigint;
    try {
      amountZat = zecStringToZatoshis(amountInput.value);
    } catch (err) {
      const msg =
        err instanceof AmountValidationError || err instanceof Error
          ? err.message
          : 'Enter a valid positive ZEC amount.';
      showAmountValidationError(msg);
      return;
    }
    activeAmountDisplay = formatZatoshisAsZec(amountZat);
    const escapedAmount = escapeHtml(activeAmountDisplay);
    qrControls.hidden = false;

    if (currentScenario === 'wrong-net') {
      stepInstruction.innerHTML =
        'On iPhone, tap <strong>Scan</strong> — Vizor Vault must refuse this opposite-network request.';
      scanResponseBtn.hidden = true;
    } else {
      stepInstruction.innerHTML = `On iPhone, tap <strong>Scan</strong>, review <strong>${escapedAmount} ZEC</strong>, and approve — then scan the signed response below.`;
      scanResponseBtn.hidden = false;
    }

    activePqPubKey = undefined;
    if (checkWasmReady() && connectedAccount.rawProtobuf) {
      try {
        if (currentScenario === 'quantum' && hasVerifiedPqKeys(connectedAccount)) {
          const built = buildLiveQuantumRequest({
            account: connectedAccount,
            amountZec: activeAmountDisplay,
            memo: memoInput.value,
          });
          activeRequest = built.request;
          activePqPubKey = connectedAccount.pqKeys.publicKeys[0];
        } else {
          const built = buildLiveOrchardRequest({
            account: connectedAccount,
            amountZec: activeAmountDisplay,
            memo: memoInput.value,
            wrongNetwork: currentScenario === 'wrong-net',
          });
          activeRequest = built.request;
        }
      } catch (err) {
        if (err instanceof AmountValidationError) {
          showAmountValidationError(err.message);
          return;
        }
        if (!connectedAccount.isSample) {
          showStageGuard(
            'Unable to build live request',
            err instanceof Error
              ? err.message
              : 'The offline WASM engine could not construct a PCZT for this account.'
          );
          return;
        }
        try {
          activeRequest = buildDemoSigningRequest({
            account: connectedAccount,
            scenario: currentScenario,
            amountZec: activeAmountDisplay,
            memo: memoInput.value,
          });
        } catch (fallbackErr) {
          showStageGuard(
            'Unable to build demo request',
            fallbackErr instanceof Error ? fallbackErr.message : 'Invalid demo request parameters.'
          );
          return;
        }
      }
    } else if (connectedAccount.isSample) {
      try {
        activeRequest = buildDemoSigningRequest({
          account: connectedAccount,
          scenario: currentScenario,
          amountZec: activeAmountDisplay,
          memo: memoInput.value,
        });
      } catch (err) {
        showStageGuard(
          'Unable to build demo request',
          err instanceof Error ? err.message : 'Invalid demo request parameters.'
        );
        return;
      }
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
      fountainTimer = setInterval(() => {
        currentFrameSeq = currentFrameSeq >= cycleMax ? 1 : currentFrameSeq + 1;
        renderRequestFrame();
      }, FOUNTAIN_INTERVAL_MS);
    }
  }

  // ── Step 3: Verification Result ──────────────────────────────────────────────
  function showVerificationResult(result: VerificationResult): void {
    verifyScanner.stop();
    if (connectedAccount && activeRequest) {
      lastVerification = {
        result,
        accountCommitmentHex: bytesToHex(connectedAccount.accountCommitment),
        scenario: currentScenario,
        roundDigestHex: bytesToHex(activeRequest.roundDigest),
      };
    } else {
      clearVerificationCache();
    }
    verifyScanSubstage.hidden = true;
    verifyResultSubstage.hidden = false;

    const presentation = describeVerificationOutcome(result);
    resultEmblem.classList.toggle('is-error', presentation.tone === 'error');
    resultEmblem.classList.toggle('is-unverified', presentation.tone === 'unverified');

    if (presentation.tone === 'verified') {
      resultIcon.innerHTML =
        '<path d="M5.5 12.5L10 17L18.5 7.5" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>';
      kvBinding.innerHTML = `<span class="kv-status-ok">${escapeHtml(presentation.bindingStatusLabel)}</span><span class="kv-mid">·</span>${shortHex(result.roundDigestHex)}`;
    } else if (presentation.tone === 'unverified') {
      resultIcon.innerHTML =
        '<path d="M12 7.5V12.5" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/><circle cx="12" cy="16.2" r="1.2" fill="currentColor"/>';
      kvBinding.innerHTML = `<span class="kv-status-warn">${escapeHtml(presentation.bindingStatusLabel)}</span><span class="kv-mid">·</span>${shortHex(result.roundDigestHex)}`;
    } else {
      resultIcon.innerHTML =
        '<path d="M8 8L16 16M16 8L8 16" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/>';
      kvBinding.innerHTML = `<span class="kv-status-err">${escapeHtml(presentation.bindingStatusLabel)}</span><span class="kv-mid">·</span>${shortHex(result.roundDigestHex)}`;
    }

    resultTitle.textContent = presentation.title;
    resultSubtitle.textContent = presentation.subtitle;
    if (resultFootnote) {
      resultFootnote.textContent = presentation.footnote;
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
    clearVerificationCache();
    responseReassembler.setPendingBonsai(currentScenario === 'quantum');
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
    clearVerificationCache();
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

    if (currentStep === 1) {
      clearVerificationCache();
      accountReassembler.reset();
      connectError.hidden = true;
      connectProgress.hidden = true;
      syncStepperState();
      void connectScanner.start(selectedCameraId);
    } else if (currentStep === 2) {
      clearVerificationCache();
      rebuildRequestStage();
    } else if (currentStep === 3) {
      if (!canEnterStep(3) || !activeRequest) {
        setStep(2);
        return;
      }
      const cached = getValidCachedVerification();
      if (options?.showDemoResult || cached) {
        const result =
          cached ??
          verifySigningRoundResponse(
            activeRequest,
            buildSimulatedResponse(
              activeRequest,
              currentScenario === 'quantum' ? PoolId.QuantumSafe : PoolId.Orchard
            ),
            { simulated: true }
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

  doc.getElementById('brandLink')?.addEventListener('click', (e) => {
    e.preventDefault();
    setStep(1);
  });

  useSampleBtn.addEventListener('click', () => {
    connectedAccount = loadSampleTestnetAccount();
    activeRequest = null;
    clearVerificationCache();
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
    clearVerificationCache();
    setStep(3);
  });

  backToRequestBtn.addEventListener('click', () => {
    clearVerificationCache();
    setStep(2);
  });

  simulateVerifyBtn.addEventListener('click', () => {
    if (!activeRequest) return;
    const pool = currentScenario === 'quantum' ? PoolId.QuantumSafe : PoolId.Orchard;
    const simResp = buildSimulatedResponse(activeRequest, pool);
    showVerificationResult(verifySigningRoundResponse(activeRequest, simResp, { simulated: true }));
  });

  tryAnotherBtn.addEventListener('click', () => {
    clearVerificationCache();
    setStep(2);
  });

  // Always start at Step 1 (zero silent sample auto-load).
  // Only `?demo=verified` explicitly opts into the simulated result preview.
  const params = new URLSearchParams(search);
  if (params.get('demo') === 'verified') {
    connectedAccount = loadSampleTestnetAccount();
    updateEnvTag();
    activeAmountDisplay = formatZatoshisAsZec(zecStringToZatoshis(amountInput.value));
    activeRequest = buildDemoSigningRequest({
      account: connectedAccount,
      scenario: 'shielded',
      amountZec: activeAmountDisplay,
      memo: memoInput.value,
    });
    setStep(3, { showDemoResult: true });
  } else {
    setStep(1);
  }

  return {
    getStep: () => currentStep,
    getScenario: () => currentScenario,
    getConnectedAccount: () => connectedAccount,
    getActiveRequest: () => activeRequest,
    getLastVerification: () => lastVerification,
    canEnterStep,
    setStep,
    selectScenario,
    setConnectedAccountForTest(account: AccountExport | null) {
      connectedAccount = account;
      activeRequest = null;
      clearVerificationCache();
      updateEnvTag();
      if (account) {
        setStep(2);
      } else {
        setStep(1);
      }
    },
    connectCallbacks,
    verifyCallbacks,
    destroy() {
      stopFountain();
      connectScanner.stop();
      verifyScanner.stop();
    },
  };
}

if (typeof document !== 'undefined' && document.getElementById('stage-1')) {
  mountCompanionApp();
}

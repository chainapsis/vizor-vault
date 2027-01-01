import '@fontsource-variable/geist';
import '@fontsource-variable/geist-mono';
import './style.css';
import {
  AccountExport,
  AmountValidationError,
  MessageKind,
  NetworkId,
  QrFrameEncoder,
  QrFrameReassembler,
  SigningRoundRequest,
  VerificationResult,
  bytesEqual,
  bytesToHex,
  createRequestFrameEncoder,
  decodeAccountExportProtobuf,
  decodeSigningRoundResponseProtobuf,
  describeVerificationOutcome,
  formatZatoshisAsZec,
  hasShieldedPqKeys,
  hasVerifiedPqKeys,
  networkLabel,
  verifySigningRoundResponse,
  zecStringToZatoshis,
} from './protocol/protocol';
import type { DemoScenario } from './protocol/sample';
import { renderQrToSvg } from './qr/render';
import { CameraDevice, QrScannerCallbacks, WebcamQrScanner } from './qr/scanner';
import {
  BuiltNu9Request,
  buildLiveKeyUpgradeRequest,
  buildLiveNu9PaymentRequest,
  buildLiveOrchardRequest,
  buildLivePostQuantumRequest,
  deriveHybridReceiveAddress,
  deriveReceiveAddress,
  initWasmEngine,
  isWasmReady,
  verifyLiveHwksResponse,
  verifyLiveRoundResponse,
} from './wasm/engine';

type Density = 'low' | 'med' | 'high';

const DENSITY_BYTES: Record<Density, number> = {
  low: 160,
  med: 360,
  high: 720,
};

const FOUNTAIN_INTERVAL_MS = 280;
const COPIED_LABEL_MS = 1600;

const SCENARIO_LABELS: Record<DemoScenario, string> = {
  shielded: 'Ironwood',
  postQuantum: 'Post-quantum',
  'verify-addr': 'Unified Address',
  'wrong-net': 'Ironwood',
  'key-upgrade': 'Key upgrade',
  'nu9-shielded': 'NU9 shielded',
  'hybrid-send': 'Hybrid',
  'verify-hybrid': 'Hybrid address',
};

/** Scenarios that show an address to check and sign nothing. */
function isAddressScenario(scenario: DemoScenario): boolean {
  return scenario === 'verify-addr' || scenario === 'verify-hybrid';
}

/** NU9 requests: a key upgrade, or a payment from the upgraded keys. */
function isNu9RequestScenario(scenario: DemoScenario): boolean {
  return scenario === 'key-upgrade' || scenario === 'nu9-shielded' || scenario === 'hybrid-send';
}

function needsShieldedPqKeys(scenario: DemoScenario): boolean {
  return isNu9RequestScenario(scenario) || scenario === 'verify-hybrid';
}

/** Vault shows an NU9 memo only as printable ASCII and refuses any other. */
function isPrintableAscii(text: string): boolean {
  return /^[\n\x20-\x7e]*$/.test(text);
}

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
  setStep: (step: number) => void;
  selectScenario: (scenario: DemoScenario) => void;
  setConnectedAccountForTest: (account: AccountExport | null) => void;
  connectCallbacks: QrScannerCallbacks;
  verifyCallbacks: QrScannerCallbacks;
  destroy: () => void;
}

export function mountCompanionApp(opts?: CompanionAppOptions): CompanionAppController {
  const doc = opts?.doc ?? document;
  const checkWasmReady = opts?.wasmReadyOverride ?? isWasmReady;
  const renderQr = opts?.renderQr ?? renderQrToSvg;

  // DOM references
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
  const addressPanel = doc.getElementById('addressPanel') as HTMLDivElement | null;
  const addressText = doc.getElementById('addressText') as HTMLTextAreaElement | null;
  const qrZoomBtn = doc.getElementById('qrZoomBtn') as HTMLButtonElement | null;
  const copyAddressBtn = doc.getElementById('copyAddressBtn') as HTMLButtonElement | null;
  const editDisclosureBtn = doc.getElementById('editDisclosureBtn') as HTMLButtonElement;
  const inlineEditor = doc.getElementById('inlineEditor') as HTMLDivElement;
  const amountInput = doc.getElementById('amountInput') as HTMLInputElement;
  const editDisclosureLabel = doc.getElementById('editDisclosureLabel') as HTMLSpanElement;
  const memoField = doc.getElementById('memoField') as HTMLDivElement;
  const memoNote = doc.getElementById('memoNote') as HTMLParagraphElement;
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
  const resultEmblem = doc.getElementById('resultEmblem') as HTMLDivElement;
  const resultIcon = doc.getElementById('resultIcon') as unknown as SVGSVGElement;
  const resultTitle = doc.getElementById('resultTitle') as HTMLHeadingElement;
  const resultSubtitle = doc.getElementById('resultSubtitle') as HTMLParagraphElement;
  const resultFootnote = doc.getElementById('resultFootnote') as HTMLParagraphElement | null;
  const kvBinding = doc.getElementById('kvBinding') as HTMLElement;
  const kvDigest = doc.getElementById('kvDigest') as HTMLElement;
  const kvDigestLabel = doc.getElementById('kvDigestLabel');
  const kvAccount = doc.getElementById('kvAccount') as HTMLElement;
  const tryAnotherBtn = doc.getElementById('tryAnotherBtn') as HTMLButtonElement;

  // Application state
  const accountGuide = doc.getElementById('accountGuide')!;
  const postQuantumGuide = doc.getElementById('postQuantumGuide')!;
  const cancelPostQuantum = doc.getElementById('cancelPostQuantum')!;
  let addingPostQuantumKeys = false;
  let currentStep = 1;
  let connectedAccount: AccountExport | null = null;
  let currentScenario: DemoScenario = 'shielded';
  let currentDensity: Density = 'med';
  let activeRequest: SigningRoundRequest | null = null;
  // Set with the NU9 request it describes. Any other active request ignores it.
  let activeNu9: BuiltNu9Request | null = null;
  let copiedTimer: ReturnType<typeof setTimeout> | null = null;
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

  function clearVerificationCache(): void {
    lastVerification = null;
  }

  function getValidCachedVerification(): VerificationResult | null {
    if (!lastVerification || !connectedAccount || !activeRequest) return null;
    if (!scenarioCanBeVerified()) return null;
    if (
      lastVerification.accountCommitmentHex !== bytesToHex(connectedAccount.accountCommitment) ||
      lastVerification.scenario !== currentScenario ||
      lastVerification.roundDigestHex !== bytesToHex(activeRequest.roundDigest)
    ) {
      return null;
    }
    return lastVerification.result;
  }

  /** The scenario returns a signed response, and the account has the keys it needs. */
  function scenarioCanBeVerified(): boolean {
    if (isAddressScenario(currentScenario) || currentScenario === 'wrong-net') return false;
    if (currentScenario === 'postQuantum' && !hasVerifiedPqKeys(connectedAccount)) return false;
    if (needsShieldedPqKeys(currentScenario) && !hasShieldedPqKeys(connectedAccount)) return false;
    return true;
  }

  function currentNu9Request(): BuiltNu9Request | null {
    return activeNu9 && activeNu9.request === activeRequest ? activeNu9 : null;
  }

  function canEnterStep(step: number): boolean {
    if (step === 1) return true;
    if (!connectedAccount) return false;
    if (step === 2) return true;
    if (step === 3) {
      return scenarioCanBeVerified() && activeRequest !== null;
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
      if (currentStep !== 1) return;
      try {
        connectError.hidden = true;
        const progress = accountReassembler.receive(raw);
        if (progress.status === 'complete' && progress.payload) {
          const account = decodeAccountExportProtobuf(progress.payload);
          connectProgress.hidden = true;
          if (addingPostQuantumKeys) {
            if (
              !connectedAccount ||
              !bytesEqual(account.accountCommitment, connectedAccount.accountCommitment)
            ) {
              throw new Error('Different account. Scan the QR for your connected account.');
            }
            if (!hasVerifiedPqKeys(account)) {
              throw new Error('Turn on Post-quantum transparent in Vault and show the new QR.');
            }
          }
          connectedAccount = account;
          activeRequest = null;
          clearVerificationCache();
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
          const nu9 = currentNu9Request();
          let result: VerificationResult;
          if (nu9) {
            const response = decodeSigningRoundResponseProtobuf(progress.payload, {
              pendingFormat: nu9.format,
            });
            // Only the engine that built the transaction can check its authorization.
            if (!connectedAccount || !checkWasmReady()) {
              throw new Error('The offline verifier is unavailable. Reload the page and try again.');
            }
            result = verifyLiveHwksResponse(connectedAccount, nu9, response);
          } else {
            const pendingBonsai = currentScenario === 'postQuantum';
            const response = decodeSigningRoundResponseProtobuf(progress.payload, {
              pendingBonsai,
            });
            result = checkWasmReady()
              ? verifyLiveRoundResponse(activeRequest, response, activePqPubKey)
              : verifySigningRoundResponse(activeRequest, response, { simulated: false });
          }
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
      ? 'Post-quantum'
      : connectedAccount.pqKeys
        ? 'Shielded only (PQ unverified)'
        : 'Shielded only';
    connectedAccountMeta.innerHTML =
      `<span><span class="context-name">${name}</span>` +
      `<span class="context-sep">·</span>` +
      `<span class="context-mono">${shortId}</span>` +
      `<span class="context-sep">·</span>` +
      `<span>${net}</span></span>` +
      `<span>${mode}</span>`;
  }

  function renderVerifyContextBar(): void {
    if (!activeRequest) return;
    const amount = escapeHtml(activeAmountDisplay);
    const poolText = SCENARIO_LABELS[currentScenario];
    const digest = shortHex(bytesToHex(activeRequest.roundDigest));
    verifyContextMeta.innerHTML =
      `<span>Verifying: ` +
      `<span class="context-name">${amount} ZEC</span>` +
      `<span class="context-sep">·</span>` +
      `<span>${poolText}</span></span>` +
      `<span class="context-mono">${digest}</span>`;
  }

  function setRequestControlsVisible(visible: boolean): void {
    qrControls.hidden = !visible;
    editDisclosureBtn.hidden = !visible;
    if (!visible) {
      inlineEditor.classList.remove('is-open');
      editDisclosureBtn.setAttribute('aria-expanded', 'false');
    }
  }

  function clearAmountError(): void {
    amountInput.removeAttribute('aria-invalid');
    memoInput.removeAttribute('aria-invalid');
    if (requestError) {
      requestError.hidden = true;
      requestError.textContent = '';
    }
  }

  function showAmountValidationError(message: string): void {
    showRequestInputError(amountInput, 'amount', message);
  }

  /** Keep the editor open on the field that stops the request from being built. */
  function showRequestInputError(
    input: HTMLInputElement,
    field: 'amount' | 'memo',
    message: string
  ): void {
    stopFountain();
    clearVerificationCache();
    clearAmountError();
    activeRequest = null;
    activePqPubKey = undefined;
    activeEncoder = null;
    stageGuardCard.hidden = true;
    stepInstruction.hidden = false;
    stepInstruction.textContent =
      field === 'amount'
        ? 'Enter a valid ZEC amount to generate a signing request QR.'
        : 'Enter a plain-text memo to generate a signing request QR.';
    qrPlate.hidden = true;
    requestQrSvg.innerHTML = '';
    qrReadout.hidden = false;
    qrReadout.textContent = `Waiting for a valid ${field}`;
    qrControls.hidden = true;
    editDisclosureBtn.hidden = false;
    inlineEditor.classList.add('is-open');
    editDisclosureBtn.setAttribute('aria-expanded', 'true');
    input.setAttribute('aria-invalid', 'true');
    if (requestError) {
      requestError.hidden = false;
      requestError.textContent = message;
    }
    scanResponseBtn.hidden = true;
    syncStepperState();
  }

  // ── Verify Hybrid: dense single QR, enlarge and copy ─────────────────────────
  function setQrZoomed(zoomed: boolean): void {
    qrPlate.classList.toggle('is-zoomed', zoomed);
    if (qrZoomBtn) {
      qrZoomBtn.setAttribute('aria-pressed', String(zoomed));
      qrZoomBtn.textContent = zoomed ? 'Shrink QR' : 'Enlarge QR';
    }
  }

  function resetCopyLabel(): void {
    if (copiedTimer !== null) {
      clearTimeout(copiedTimer);
      copiedTimer = null;
    }
    if (copyAddressBtn) copyAddressBtn.textContent = 'Copy address';
  }

  /** Show the address text under a QR too dense for the standard plate, or hide it. */
  function setAddressPanel(address: string | null): void {
    const dense = address !== null;
    setQrZoomed(false);
    resetCopyLabel();
    qrPlate.classList.toggle('is-dense', dense);
    stages[1].classList.toggle('is-dense-qr', dense);
    if (addressPanel) addressPanel.hidden = !dense;
    if (addressText) addressText.value = address ?? '';
  }

  async function copyAddress(): Promise<void> {
    const address = addressText?.value;
    if (!address || !copyAddressBtn) return;
    let copied = false;
    try {
      await navigator.clipboard.writeText(address);
      copied = true;
    } catch {
      // Clipboard access can be denied. Leave the text selected to copy by hand.
      addressText?.select?.();
    }
    resetCopyLabel();
    copyAddressBtn.textContent = copied ? 'Copied' : 'Press Ctrl/⌘+C to copy';
    copiedTimer = setTimeout(resetCopyLabel, COPIED_LABEL_MS);
  }

  function showStageGuard(title: string, body: string, addKeys = false): void {
    guardSwitchBtn.textContent = addKeys ? 'Scan account QR' : 'Switch account';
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
    setRequestControlsVisible(false);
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
      currentScenario === 'wrong-net'
        ? `${connectedAccount?.network === NetworkId.Mainnet ? 'Testnet' : 'Mainnet'} Mismatch`
        : SCENARIO_LABELS[currentScenario];

    const frameLabel =
      total === 1
        ? 'Single QR'
        : currentFrameSeq <= total
          ? `Frame ${currentFrameSeq}/${total}`
          : `Repair #${currentFrameSeq - total} (${total})`;

    qrReadout.innerHTML =
      `<span>${escapeHtml(activeAmountDisplay)} ZEC</span><span class="mid">·</span>` +
      `<span>${poolText}</span>` +
      `<span class="qr-frame"><span class="mid">·</span>${frameLabel}</span>`;
  }

  function selectScenario(scenario: DemoScenario): void {
    clearVerificationCache();
    currentScenario = scenario;
    pillButtons.forEach((b) => {
      const active = b.dataset.scenario === scenario;
      b.classList.toggle('is-active', active);
      b.setAttribute('aria-selected', String(active));
    });
    // The post-quantum request pays a transparent output, which has no memo,
    // and a key upgrade only moves the account's own funds.
    // The typed memo stays in the hidden field for the shielded scenarios.
    const hasMemo = currentScenario !== 'postQuantum' && currentScenario !== 'key-upgrade';
    memoField.hidden = !hasMemo;
    memoNote.hidden = hasMemo;
    memoNote.textContent =
      currentScenario === 'key-upgrade'
        ? 'A key upgrade moves your own funds and carries no memo.'
        : 'This post-quantum payment can’t carry a memo.';
    editDisclosureLabel.textContent = hasMemo ? 'Edit amount / memo' : 'Edit amount';
    if (currentScenario === 'postQuantum') {
      amountInput.value = '0.50';
    } else if (!isAddressScenario(currentScenario)) {
      amountInput.value = '0.25';
    }
    if (currentStep === 2) rebuildRequestStage();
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
    setAddressPanel(null);

    // post-quantum guard requires BOTH PQ keys and a verified transparent ECDSA binding signature.
    if (currentScenario === 'postQuantum' && !hasVerifiedPqKeys(connectedAccount)) {
      if (connectedAccount.pqKeys) {
        showStageGuard(
          'Unverified post-quantum key',
          'Scan a new QR from the same account to verify its post-quantum keys.',
          true
        );
      } else {
        showStageGuard(
          'Connect post-quantum keys',
          'Only Shielded keys are connected. Scan a new QR from the same account to add post-quantum keys.',
          true
        );
      }
      return;
    }

    // The NU9 scenarios need the shielded keys a current Vault adds to its account QR.
    if (needsShieldedPqKeys(currentScenario) && !hasShieldedPqKeys(connectedAccount)) {
      showStageGuard(
        'Connect NU9 keys',
        'This account QR has no NU9 shielded keys. In a Vizor Vault build with NU9 support, open Connect Vizor Wallet, show the QR and scan it again.',
        true
      );
      return;
    }

    clearAmountError();
    hideStageGuard();

    // Wait once for async WASM initialization before displaying a request or address
    // so we never silently swap an already-displayed QR mid-scan.
    if (!wasmInitSettled && !checkWasmReady() && connectedAccount.rawProtobuf) {
      activeRequest = null;
      setRequestControlsVisible(!isAddressScenario(currentScenario));
      scanResponseBtn.hidden = currentScenario === 'wrong-net' || isAddressScenario(currentScenario);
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

    if (isAddressScenario(currentScenario)) {
      const hybrid = currentScenario === 'verify-hybrid';
      activeRequest = null;
      activePqPubKey = undefined;
      activeEncoder = null;
      setRequestControlsVisible(false);
      scanResponseBtn.hidden = true;

      let addr: string;
      try {
        addr = hybrid
          ? deriveHybridReceiveAddress(connectedAccount)
          : deriveReceiveAddress(connectedAccount);
      } catch {
        showStageGuard('Unable to derive address', 'Reload the page and reconnect your account.');
        return;
      }
      if (hybrid) {
        // One byte-mode QR carries the whole lowercase address, exactly as Vault checks it.
        renderQr(requestQrSvg, new TextEncoder().encode(addr));
        setAddressPanel(addr);
        qrReadout.innerHTML =
          `${escapeHtml(shortAddress(addr))}<span class="mid">·</span>Hybrid address` +
          `<span class="qr-frame"><span class="mid">·</span>${addr.length.toLocaleString('en-US')} characters</span>`;
        stepInstruction.innerHTML =
          'In Vizor Vault, open <strong>My address</strong> and tap the scan icon at the top right. Scan this QR to confirm the hybrid address belongs to your vault.';
      } else {
        renderQr(requestQrSvg, addr);
        qrReadout.innerHTML = `${escapeHtml(shortAddress(addr))}<span class="mid">·</span>Unified Address`;
        stepInstruction.innerHTML =
          'In Vizor Vault, open <strong>My address</strong> and tap the scan icon at the top right. Scan this QR to confirm the address belongs to your vault.';
      }
      syncStepperState();
      return;
    }

    // Strictly validate ZEC amount before building a signing request.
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
    const nu9Payment = currentScenario === 'nu9-shielded' || currentScenario === 'hybrid-send';
    if (nu9Payment && !isPrintableAscii(memoInput.value.trim())) {
      showRequestInputError(
        memoInput,
        'memo',
        'Use plain English letters, digits and punctuation. Vault shows an NU9 memo as plain text only.'
      );
      return;
    }
    setRequestControlsVisible(true);

    if (currentScenario === 'wrong-net') {
      stepInstruction.innerHTML =
        'On your phone, tap <strong>Scan request</strong> in Vizor Vault and scan the QR. The app should reject this request because the network doesn’t match.';
      scanResponseBtn.hidden = true;
    } else if (currentScenario === 'key-upgrade') {
      stepInstruction.innerHTML = `On your phone, tap <strong>Scan request</strong> in Vizor Vault and scan the QR. Review the key upgrade moving <strong>${escapedAmount} ZEC</strong> to your new keys and slide to sign.`;
      scanResponseBtn.hidden = false;
    } else {
      stepInstruction.innerHTML = `On your phone, tap <strong>Scan request</strong> in Vizor Vault and scan the QR. Review <strong>${escapedAmount} ZEC</strong> and slide to sign.`;
      scanResponseBtn.hidden = false;
    }

    activePqPubKey = undefined;
    activeNu9 = null;
    if (checkWasmReady() && connectedAccount.rawProtobuf) {
      try {
        if (currentScenario === 'key-upgrade') {
          activeNu9 = buildLiveKeyUpgradeRequest({
            account: connectedAccount,
            amountZec: activeAmountDisplay,
          });
          activeRequest = activeNu9.request;
        } else if (nu9Payment) {
          activeNu9 = buildLiveNu9PaymentRequest({
            account: connectedAccount,
            amountZec: activeAmountDisplay,
            memo: memoInput.value,
            hybrid: currentScenario === 'hybrid-send',
          });
          activeRequest = activeNu9.request;
        } else if (currentScenario === 'postQuantum' && hasVerifiedPqKeys(connectedAccount)) {
          const built = buildLivePostQuantumRequest({
            account: connectedAccount,
            amountZec: activeAmountDisplay,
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
        showStageGuard(
          'Unable to build live request',
          err instanceof Error
            ? err.message
            : 'The offline WASM engine could not construct a request for this account.'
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

    if (kvDigestLabel) {
      kvDigestLabel.textContent =
        result.authorization === 'key-switch-proof' ? 'Proof digest' : 'Signature digest';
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
    // A key upgrade proof is as large as a post-quantum response.
    responseReassembler.setPendingBonsai(
      currentScenario === 'postQuantum' || currentNu9Request() !== null
    );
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
    activeNu9 = null;
    activePqPubKey = undefined;
    activeEncoder = null;
    clearVerificationCache();
    setStep(1);
  }

  function setStep(step: number): void {
    const requested = Math.max(1, Math.min(3, step));
    const next = canEnterStep(requested) ? requested : 1;
    currentStep = next;
    if (next !== 1) addingPostQuantumKeys = false;
    accountGuide.hidden = addingPostQuantumKeys;
    postQuantumGuide.hidden = !addingPostQuantumKeys;

    connectScanner.stop();
    verifyScanner.stop();
    stopFountain();
    setQrZoomed(false);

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
      if (cached) {
        showVerificationResult(cached);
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

  switchAccountBtn.addEventListener('click', switchAccount);
  guardSwitchBtn.addEventListener('click', () => {
    if (
      currentScenario === 'postQuantum' &&
      connectedAccount &&
      !hasVerifiedPqKeys(connectedAccount)
    ) {
      addingPostQuantumKeys = true;
      setStep(1);
    } else {
      switchAccount();
    }
  });
  cancelPostQuantum.addEventListener('click', () => {
    selectScenario('shielded');
    setStep(2);
  });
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

  qrZoomBtn?.addEventListener('click', () => {
    setQrZoomed(!qrPlate.classList.contains('is-zoomed'));
  });
  // The enlarged plate covers the page, so a tap anywhere on it closes it.
  qrPlate.addEventListener('click', () => {
    if (qrPlate.classList.contains('is-zoomed')) setQrZoomed(false);
  });
  copyAddressBtn?.addEventListener('click', () => void copyAddress());
  const onKeydown = (event: KeyboardEvent): void => {
    if (event.key === 'Escape') setQrZoomed(false);
  };
  doc.addEventListener?.('keydown', onKeydown);

  scanResponseBtn.addEventListener('click', () => {
    if (!canEnterStep(3)) return;
    clearVerificationCache();
    setStep(3);
  });

  backToRequestBtn.addEventListener('click', () => {
    clearVerificationCache();
    setStep(2);
  });

  tryAnotherBtn.addEventListener('click', () => {
    clearVerificationCache();
    setStep(2);
  });

  setStep(1);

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
      resetCopyLabel();
      doc.removeEventListener?.('keydown', onKeydown);
      connectScanner.stop();
      verifyScanner.stop();
    },
  };
}

if (typeof document !== 'undefined' && document.getElementById('stage-1')) {
  mountCompanionApp();
}

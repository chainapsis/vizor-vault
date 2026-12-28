/**
 * Browser webcam QR scanner (`getUserMedia`) for lossless binary Byte-mode QR
 * frames. Every scan reads the whole camera frame, not only the cropped preview.
 *
 * Enforces monotonic generation tokens across concurrent `start()`/`stop()`
 * transitions so superseded MediaStreams are stopped immediately without leaks
 * or duplicate rAF loops, and stops capture cleanly on hidden tabs, page unload,
 * ended tracks, or disconnected cameras.
 */

import { decodeQr, loadQrDecoder } from './decoder';

export interface CameraDevice {
  deviceId: string;
  label: string;
}

export interface QrScannerCallbacks {
  onFrame: (rawBytes: Uint8Array) => void;
  onStatus?: (status: string) => void;
  onError?: (message: string) => void;
  onDevices?: (devices: CameraDevice[], activeDeviceId: string | null) => void;
}

/**
 * Webcams with fixed focus blur a phone held close, so ask for enough pixels to
 * read a dense Vault QR from farther away. Response frames change every 167 ms;
 * the frame rate keeps a camera from trading motion for resolution.
 */
const CAPTURE_SIZE: MediaTrackConstraints = {
  width: { ideal: 1920 },
  height: { ideal: 1080 },
  frameRate: { ideal: 30 },
};

function stopMediaStreamTracks(stream: MediaStream | null): void {
  if (!stream) return;
  for (const track of stream.getTracks()) {
    try {
      track.stop();
    } catch {
      // Ignore track stop errors
    }
  }
}

function isTrackEnded(track: MediaStreamTrack | undefined): boolean {
  return !track || track.readyState === 'ended';
}

export class WebcamQrScanner {
  private stream: MediaStream | null = null;
  private rafId: number | null = null;
  private running = false;
  private state: 'stopped' | 'starting' | 'ready' = 'stopped';
  private generation = 0;
  private lastScanTs = 0;
  private requestedDeviceId: string | null = null;
  private activeDeviceId: string | null = null;
  private environmentListenersAttached = false;
  private trackCleanups: Array<() => void> = [];
  private canvas: HTMLCanvasElement | null = null;
  private ctx: CanvasRenderingContext2D | null = null;

  private readonly handleDeviceChange = (): void => {
    void this.onDeviceChange();
  };

  private readonly handleVisibilityChange = (): void => {
    if (typeof document !== 'undefined' && document.visibilityState === 'hidden' && this.running) {
      this.stop();
      this.callbacks.onStatus?.('Camera paused');
      this.callbacks.onError?.('Tab hidden — camera stopped. Click Retry camera when ready.');
    }
  };

  private readonly handlePageUnload = (): void => {
    const wasRunning = this.running;
    if (this.running || this.stream) {
      this.stop();
    }
    if (wasRunning) {
      this.callbacks.onStatus?.('Camera paused');
      this.callbacks.onError?.('Page hidden — camera stopped. Click Retry camera when ready.');
    }
  };

  constructor(
    private readonly videoEl: HTMLVideoElement,
    private readonly callbacks: QrScannerCallbacks
  ) {
    if (typeof document !== 'undefined' && typeof document.createElement === 'function') {
      this.canvas = document.createElement('canvas');
      this.ctx = this.canvas.getContext?.('2d', { willReadFrequently: true }) ?? null;
    }
  }

  private hasLiveStream(): boolean {
    if (!this.stream) return false;
    const tracks = this.stream.getVideoTracks();
    return tracks.length > 0 && tracks.every((t) => t.readyState !== 'ended');
  }

  private attachEnvironmentListeners(): void {
    if (this.environmentListenersAttached) return;
    this.environmentListenersAttached = true;
    navigator.mediaDevices?.addEventListener?.('devicechange', this.handleDeviceChange);
    if (typeof document !== 'undefined') {
      document.addEventListener?.('visibilitychange', this.handleVisibilityChange);
    }
    if (typeof window !== 'undefined') {
      window.addEventListener?.('pagehide', this.handlePageUnload);
      window.addEventListener?.('beforeunload', this.handlePageUnload);
    }
  }

  private detachEnvironmentListeners(): void {
    if (!this.environmentListenersAttached) return;
    this.environmentListenersAttached = false;
    navigator.mediaDevices?.removeEventListener?.('devicechange', this.handleDeviceChange);
    if (typeof document !== 'undefined') {
      document.removeEventListener?.('visibilitychange', this.handleVisibilityChange);
    }
    if (typeof window !== 'undefined') {
      window.removeEventListener?.('pagehide', this.handlePageUnload);
      window.removeEventListener?.('beforeunload', this.handlePageUnload);
    }
  }

  private attachTrackListeners(stream: MediaStream, gen: number): void {
    this.detachTrackListeners();
    for (const track of stream.getVideoTracks()) {
      const onEnded = (): void => {
        if (!this.running || this.generation !== gen) return;
        this.activeDeviceId = null;
        this.stop();
        void this.refreshDevices(this.generation, true);
        this.callbacks.onStatus?.('Camera paused');
        this.callbacks.onError?.('Camera disconnected or permission was revoked.');
      };
      track.addEventListener?.('ended', onEnded);
      this.trackCleanups.push(() => {
        track.removeEventListener?.('ended', onEnded);
      });
    }
  }

  private detachTrackListeners(): void {
    if (this.trackCleanups.length === 0) return;
    const cleanups = this.trackCleanups;
    this.trackCleanups = [];
    for (const fn of cleanups) {
      try {
        fn();
      } catch {
        // Ignore listener removal errors
      }
    }
  }

  private cancelRaf(): void {
    if (this.rafId !== null && typeof cancelAnimationFrame === 'function') {
      cancelAnimationFrame(this.rafId);
    }
    this.rafId = null;
  }

  async start(deviceId?: string | null): Promise<void> {
    const targetDeviceId = deviceId || null;

    if (
      this.running &&
      this.state === 'ready' &&
      this.hasLiveStream() &&
      (targetDeviceId === null || targetDeviceId === this.activeDeviceId)
    ) {
      return;
    }
    if (
      this.running &&
      this.state === 'starting' &&
      targetDeviceId !== null &&
      targetDeviceId === this.requestedDeviceId
    ) {
      return;
    }

    // Tear down any existing or superseded start cleanly first.
    this.teardownActiveResources();

    if (typeof document !== 'undefined' && document.visibilityState === 'hidden') {
      this.callbacks.onStatus?.('Camera paused');
      this.callbacks.onError?.('Tab hidden — camera paused. Click Retry camera when ready.');
      return;
    }
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      this.callbacks.onStatus?.('Camera unavailable');
      this.callbacks.onError?.('Browser camera API unavailable in this context.');
      return;
    }

    const gen = ++this.generation;
    const isCurrent = (): boolean => this.running && this.generation === gen;

    this.running = true;
    this.state = 'starting';
    this.requestedDeviceId = targetDeviceId;
    this.attachEnvironmentListeners();
    this.callbacks.onStatus?.('Starting camera');

    const fallbackConstraint: MediaTrackConstraints = {
      facingMode: { ideal: 'environment' },
      ...CAPTURE_SIZE,
    };
    const videoConstraint: MediaTrackConstraints = targetDeviceId
      ? { deviceId: { exact: targetDeviceId }, ...CAPTURE_SIZE }
      : fallbackConstraint;

    let acquiredStream: MediaStream | null = null;
    try {
      await this.refreshDevices(gen);
      if (!isCurrent()) return;

      try {
        acquiredStream = await navigator.mediaDevices.getUserMedia({
          video: videoConstraint,
          audio: false,
        });
      } catch (err) {
        if (!isCurrent()) return;
        const name = err instanceof DOMException ? err.name : (err as Error)?.name;
        if (
          targetDeviceId &&
          (name === 'OverconstrainedError' ||
            name === 'NotFoundError' ||
            name === 'NotReadableError')
        ) {
          acquiredStream = await navigator.mediaDevices.getUserMedia({
            video: fallbackConstraint,
            audio: false,
          });
        } else if (name === 'OverconstrainedError' || name === 'NotFoundError') {
          acquiredStream = await navigator.mediaDevices.getUserMedia({
            video: true,
            audio: false,
          });
        } else {
          throw err;
        }
      }

      if (
        !isCurrent() ||
        (typeof document !== 'undefined' && document.visibilityState === 'hidden')
      ) {
        stopMediaStreamTracks(acquiredStream);
        acquiredStream = null;
        if (isCurrent()) {
          this.stop();
          this.callbacks.onStatus?.('Camera paused');
        }
        return;
      }

      const track = acquiredStream.getVideoTracks()[0];
      if (isTrackEnded(track)) {
        stopMediaStreamTracks(acquiredStream);
        acquiredStream = null;
        throw new Error('Camera stream ended before playback started.');
      }

      this.stopStream();
      this.stream = acquiredStream;
      acquiredStream = null;
      this.activeDeviceId = track.getSettings?.().deviceId || targetDeviceId;
      this.attachTrackListeners(this.stream, gen);

      this.videoEl.srcObject = this.stream;
      this.videoEl.setAttribute?.('playsinline', 'true');
      this.videoEl.muted = true;
      await this.videoEl.play();

      if (!isCurrent()) return;
      if (isTrackEnded(track)) {
        throw new Error('Camera disconnected during startup.');
      }

      await this.refreshDevices(gen);
      if (!isCurrent()) return;
      await loadQrDecoder();
      if (!isCurrent()) return;

      this.state = 'ready';
      this.callbacks.onStatus?.('Camera ready');
      this.scheduleNext(gen);
    } catch (err) {
      stopMediaStreamTracks(acquiredStream);
      acquiredStream = null;
      if (!isCurrent()) {
        return;
      }
      this.running = false;
      this.state = 'stopped';
      this.requestedDeviceId = null;
      this.activeDeviceId = null;
      this.detachTrackListeners();
      this.detachEnvironmentListeners();
      this.cancelRaf();
      this.stopStream();
      await this.refreshDevices(gen, true);
      if (this.generation !== gen) return;
      const msg = err instanceof Error ? err.message : 'Camera permission denied';
      this.callbacks.onStatus?.('Camera paused');
      this.callbacks.onError?.(msg);
    } finally {
      stopMediaStreamTracks(acquiredStream);
      if (!this.running) {
        this.detachTrackListeners();
        this.detachEnvironmentListeners();
        this.cancelRaf();
      }
    }
  }

  private async onDeviceChange(): Promise<void> {
    const gen = this.generation;
    const cameras = await this.refreshDevices(gen);
    if (!this.running || this.generation !== gen || cameras === null) return;
    if (
      this.state === 'ready' &&
      this.activeDeviceId &&
      !cameras.some((c) => c.deviceId === this.activeDeviceId)
    ) {
      this.activeDeviceId = null;
      this.stop();
      this.callbacks.onDevices?.(cameras, null);
      this.callbacks.onStatus?.('Camera paused');
      this.callbacks.onError?.('Active camera was disconnected.');
    }
  }

  private async refreshDevices(gen: number, allowWhenStopped = false): Promise<CameraDevice[] | null> {
    if (!navigator.mediaDevices?.enumerateDevices) return null;
    try {
      const all = await navigator.mediaDevices.enumerateDevices();
      const cameras: CameraDevice[] = all
        .filter((d) => d.kind === 'videoinput')
        .map((d, index) => ({
          deviceId: d.deviceId,
          label: d.label.trim() || `Camera ${index + 1}`,
        }));
      if (this.generation === gen && (this.running || allowWhenStopped)) {
        this.callbacks.onDevices?.(cameras, this.activeDeviceId);
      }
      return cameras;
    } catch {
      return null;
    }
  }

  private teardownActiveResources(): void {
    this.running = false;
    this.state = 'stopped';
    this.requestedDeviceId = null;
    this.activeDeviceId = null;
    this.detachTrackListeners();
    this.detachEnvironmentListeners();
    this.cancelRaf();
    this.stopStream();
  }

  stop(): void {
    this.generation += 1;
    this.teardownActiveResources();
  }

  private stopStream(): void {
    if (this.stream) {
      const s = this.stream;
      this.stream = null;
      stopMediaStreamTracks(s);
    }
    this.videoEl.srcObject = null;
  }

  private scheduleNext(gen: number): void {
    if (!this.running || this.generation !== gen) return;
    this.cancelRaf();
    if (typeof requestAnimationFrame !== 'function') return;
    this.rafId = requestAnimationFrame((ts) => {
      this.rafId = null;
      void this.tick(ts, gen);
    });
  }

  private async tick(ts: number, gen: number): Promise<void> {
    if (!this.running || this.generation !== gen) return;
    // Scan at ~10 Hz to keep CPU/battery cool
    if (ts - this.lastScanTs >= 100 && this.videoEl.readyState >= 2) {
      this.lastScanTs = ts;
      try {
        if (
          this.canvas &&
          this.ctx &&
          this.videoEl.videoWidth > 0 &&
          this.videoEl.videoHeight > 0
        ) {
          this.canvas.width = this.videoEl.videoWidth;
          this.canvas.height = this.videoEl.videoHeight;
          this.ctx.drawImage(this.videoEl, 0, 0, this.canvas.width, this.canvas.height);
          const img = this.ctx.getImageData(0, 0, this.canvas.width, this.canvas.height);
          const bytes = await decodeQr(img);
          if (bytes && this.running && this.generation === gen) {
            this.callbacks.onFrame(bytes);
          }
        }
      } catch {
        // Ignore transient frame decode errors
      }
    }
    if (this.running && this.generation === gen) {
      this.scheduleNext(gen);
    }
  }
}

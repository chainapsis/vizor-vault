/**
 * Browser webcam QR scanner (`getUserMedia`) using native `BarcodeDetector`
 * when available with automatic `jsQR` canvas fallback.
 */

import jsQR from 'jsqr';

interface BarcodeDetectorLike {
  detect(source: HTMLVideoElement): Promise<Array<{ rawValue: string }>>;
}

declare global {
  interface Window {
    BarcodeDetector?: new (options?: { formats?: string[] }) => BarcodeDetectorLike;
  }
}

export interface CameraDevice {
  deviceId: string;
  label: string;
}

export interface QrScannerCallbacks {
  onCode: (rawValue: string) => void;
  onStatus?: (status: string) => void;
  onError?: (message: string) => void;
  onDevices?: (devices: CameraDevice[], activeDeviceId: string | null) => void;
}

export class WebcamQrScanner {
  private stream: MediaStream | null = null;
  private rafId: number | null = null;
  private running = false;
  private lastScanTs = 0;
  private activeDeviceId: string | null = null;
  private detector: BarcodeDetectorLike | null = null;
  private canvas: HTMLCanvasElement;
  private ctx: CanvasRenderingContext2D | null;
  private readonly handleDeviceChange = (): void => {
    void this.refreshDevices();
  };

  constructor(
    private readonly videoEl: HTMLVideoElement,
    private readonly callbacks: QrScannerCallbacks
  ) {
    this.canvas = document.createElement('canvas');
    this.ctx = this.canvas.getContext('2d', { willReadFrequently: true });
    if (typeof window !== 'undefined' && typeof window.BarcodeDetector === 'function') {
      try {
        this.detector = new window.BarcodeDetector({ formats: ['qr_code'] });
      } catch {
        this.detector = null;
      }
    }
  }

  async start(deviceId?: string | null): Promise<void> {
    if (this.running) {
      if (deviceId && deviceId !== this.activeDeviceId) {
        this.stop();
      } else {
        return;
      }
    }
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      this.callbacks.onStatus?.('Camera unavailable');
      this.callbacks.onError?.('Browser camera API unavailable in this context.');
      return;
    }

    this.running = true;
    this.callbacks.onStatus?.('Starting camera');
    navigator.mediaDevices.addEventListener?.('devicechange', this.handleDeviceChange);
    const fallbackConstraint: MediaTrackConstraints = {
      facingMode: { ideal: 'environment' },
      width: { ideal: 1280 },
      height: { ideal: 720 },
    };
    const videoConstraint: MediaTrackConstraints = deviceId
      ? {
          deviceId: { exact: deviceId },
          width: { ideal: 1280 },
          height: { ideal: 720 },
        }
      : fallbackConstraint;
    try {
      await this.refreshDevices();
      try {
        this.stream = await navigator.mediaDevices.getUserMedia({
          video: videoConstraint,
          audio: false,
        });
      } catch (err) {
        const name = err instanceof DOMException ? err.name : (err as Error)?.name;
        if (
          deviceId &&
          (name === 'OverconstrainedError' || name === 'NotFoundError' || name === 'NotReadableError')
        ) {
          this.stream = await navigator.mediaDevices.getUserMedia({
            video: fallbackConstraint,
            audio: false,
          });
        } else if (name === 'OverconstrainedError' || name === 'NotFoundError') {
          this.stream = await navigator.mediaDevices.getUserMedia({
            video: true,
            audio: false,
          });
        } else {
          throw err;
        }
      }
      if (!this.running) {
        this.stopStream();
        return;
      }
      const track = this.stream.getVideoTracks()[0];
      this.activeDeviceId = track?.getSettings().deviceId ?? deviceId ?? null;
      this.videoEl.srcObject = this.stream;
      this.videoEl.setAttribute('playsinline', 'true');
      this.videoEl.muted = true;
      await this.videoEl.play();
      navigator.mediaDevices.addEventListener?.('devicechange', this.handleDeviceChange);
      await this.refreshDevices();
      this.callbacks.onStatus?.('Camera ready');
      this.scheduleNext();
    } catch (err) {
      this.running = false;
      this.stopStream();
      await this.refreshDevices();
      const msg = err instanceof Error ? err.message : 'Camera permission denied';
      this.callbacks.onStatus?.('Camera paused');
      this.callbacks.onError?.(msg);
    }
  }

  private async refreshDevices(): Promise<void> {
    if (!navigator.mediaDevices?.enumerateDevices) return;
    try {
      const all = await navigator.mediaDevices.enumerateDevices();
      const cameras: CameraDevice[] = all
        .filter((d) => d.kind === 'videoinput')
        .map((d, index) => ({
          deviceId: d.deviceId,
          label: d.label.trim() || `Camera ${index + 1}`,
        }));
      this.callbacks.onDevices?.(cameras, this.activeDeviceId);
    } catch {
      // Ignore enumerateDevices errors
    }
  }

  stop(): void {
    this.running = false;
    navigator.mediaDevices?.removeEventListener?.('devicechange', this.handleDeviceChange);
    if (this.rafId !== null) {
      cancelAnimationFrame(this.rafId);
      this.rafId = null;
    }
    this.stopStream();
  }

  private stopStream(): void {
    if (this.stream) {
      for (const track of this.stream.getTracks()) {
        track.stop();
      }
      this.stream = null;
    }
    this.videoEl.srcObject = null;
  }

  private scheduleNext(): void {
    if (!this.running) return;
    this.rafId = requestAnimationFrame((ts) => {
      void this.tick(ts);
    });
  }

  private async tick(ts: number): Promise<void> {
    if (!this.running) return;
    // Scan at ~10 Hz to keep CPU/battery cool
    if (ts - this.lastScanTs >= 100 && this.videoEl.readyState >= 2) {
      this.lastScanTs = ts;
      try {
        if (this.detector) {
          const results = await this.detector.detect(this.videoEl);
          for (const item of results) {
            if (item.rawValue) {
              this.callbacks.onCode(item.rawValue);
            }
          }
        } else if (this.ctx && this.videoEl.videoWidth > 0 && this.videoEl.videoHeight > 0) {
          this.canvas.width = this.videoEl.videoWidth;
          this.canvas.height = this.videoEl.videoHeight;
          this.ctx.drawImage(this.videoEl, 0, 0, this.canvas.width, this.canvas.height);
          const img = this.ctx.getImageData(0, 0, this.canvas.width, this.canvas.height);
          const decoded = jsQR(img.data, img.width, img.height, {
            inversionAttempts: 'dontInvert',
          });
          if (decoded?.data) {
            this.callbacks.onCode(decoded.data);
          }
        }
      } catch {
        // Ignore transient frame decode errors
      }
    }
    this.scheduleNext();
  }
}

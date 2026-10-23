# Public synthetic camera frames

Captured by Claude's QR bench on Samsung SM-A536N on 2026-10-23, using
CameraX 1.6.2 at 1280×720, rotated to portrait 720×1280. Each `.y.z` file is
unaltered zlib-compressed raw 8-bit luminance (921600 bytes after inflation).
The display showed a synthetic 200-byte UR part, QR version 16, at 264 pixels
on a Mac Retina display with a white page. There is no wallet data.

Source evidence: external report `qrbench-android-frames-2026-10-23`, its
README and Replay.java, and `claude-qr-transport-bench-2026-10-23.md`.
The three compressed files are byte-identical copies of that evidence.
Each adjacent `.txt` freezes the full synthetic QR decoded by ZXing 3.5.4
GlobalHistogram with QR-only / UTF-8 hints. The fixture tests verify the
old Hybrid failure and the production decoder's exact recovery.

These are host pixel-decoder regressions, not a production-camera benchmark,
request-ingestion acceptance or physical device validation of this patch.

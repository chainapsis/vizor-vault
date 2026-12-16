package com.keplr.vizor.vault

/** Install synthetic camera state without exposing a production setter. */
internal fun AndroidScanSession.installTestCapture(record: ScanCaptureRecord?) {
    AndroidCameraSession::class.java.getDeclaredField("currentCapture").apply { isAccessible = true }.set(this, record)
}

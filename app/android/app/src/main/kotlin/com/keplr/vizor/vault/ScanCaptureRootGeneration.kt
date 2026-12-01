package com.keplr.vizor.vault

/** Process-wide native identity survives Activity replacement and never wraps. */
internal object ScanCaptureRootGeneration {
    private var value = 0L
    @Synchronized fun next(): Long {
        if (value == Long.MAX_VALUE) throw VaultFailure(VaultFailureCode.STORAGE)
        return ++value
    }
}

package com.chainapsis.seal

object NativeBridge {
    init {
        System.loadLibrary("seal_mobile")
    }

    external fun call(payload: ByteArray): ByteArray
}

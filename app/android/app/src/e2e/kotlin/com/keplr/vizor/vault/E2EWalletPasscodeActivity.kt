package com.keplr.vizor.vault

import android.app.Activity
import android.os.Bundle
import android.widget.FrameLayout

/** Test-APK-only host for production native passcode UI without a Flutter engine. */
class E2EWalletPasscodeActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContentView(FrameLayout(this))
    }
}

package com.keplr.vizor.vault

import androidx.camera.core.CameraSelector
import androidx.camera.core.CameraXConfig
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [30, 35])
class VaultApplicationTest {
    @Test fun manifestApplicationProvidesBackCameraLimitedCamera2Config() {
        val application = RuntimeEnvironment.getApplication()
        assertTrue(application is VaultApplication)
        val config = (application as CameraXConfig.Provider).cameraXConfig
        assertSame(CameraSelector.DEFAULT_BACK_CAMERA, config.getAvailableCamerasLimiter(null))
        assertNotNull(config.getCameraFactoryProvider(null))
        assertNotNull(config.getDeviceSurfaceManagerProvider(null))
        assertNotNull(config.getUseCaseConfigFactoryProvider(null))
    }
}

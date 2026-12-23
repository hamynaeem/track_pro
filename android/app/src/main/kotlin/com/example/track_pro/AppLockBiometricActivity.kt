package com.example.track_pro

import android.app.Activity
import android.content.DialogInterface
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal

class AppLockBiometricActivity : Activity() {

    private var cancellationSignal: CancellationSignal? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val targetPkg = intent?.getStringExtra("target_package")
        val appLabel = intent?.getStringExtra("app_label") ?: "Protected App"
        if (targetPkg.isNullOrBlank() || Build.VERSION.SDK_INT < Build.VERSION_CODES.P) {
            finish()
            return
        }

        val signal = CancellationSignal()
        cancellationSignal = signal
        val prompt = BiometricPrompt.Builder(this)
            .setTitle("Unlock $appLabel")
            .setSubtitle("Verify your identity to open this locked application")
            .setNegativeButton(
                "Use PIN / Pattern",
                mainExecutor,
                DialogInterface.OnClickListener { _, _ -> finish() },
            )
            .build()

        prompt.authenticate(
            signal,
            mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                    super.onAuthenticationSucceeded(result)
                    AppLockMonitorService.unlockedByBiometricPkg = targetPkg
                    AppLockMonitorService.instance?.notifyBiometricUnlocked(targetPkg)
                    finish()
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                    super.onAuthenticationError(errorCode, errString)
                    finish()
                }
            },
        )
    }

    override fun onDestroy() {
        cancellationSignal?.cancel()
        super.onDestroy()
    }
}

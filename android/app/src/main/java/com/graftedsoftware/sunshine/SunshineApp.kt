package com.graftedsoftware.sunshine

import android.app.Application
import android.os.Build
import android.provider.Settings
import java.util.TimeZone

class SunshineApp : Application() {
    override fun onCreate() {
        super.onCreate()
        Native.start(
            noBackupFilesDir.absolutePath,
            deviceName(),
            "Android ${Build.VERSION.RELEASE}",
            Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: "",
            TimeZone.getDefault().id,
        )
        MonitorService.metered(this)
    }

    /** The name the user gave the phone, else its model ("Pixel 9"). */
    private fun deviceName(): String {
        val given = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
        if (!given.isNullOrBlank()) return given.take(60)
        val model = Build.MODEL ?: "Android"
        val maker = Build.MANUFACTURER ?: ""
        val name = if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model"
        return name.trim().replaceFirstChar { it.uppercase() }.take(60)
    }
}

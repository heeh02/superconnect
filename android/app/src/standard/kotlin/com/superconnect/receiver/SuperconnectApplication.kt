package com.superconnect.receiver

import android.app.Application

/** Standard-product process identity established before the source service starts. */
internal class SuperconnectApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        AndroidDeviceEvidenceRuntime.initialize(packageName)
    }
}

package com.example.huginn_messenger

import android.content.Context
import android.net.wifi.WifiManager

/** Owned by the native RNS core lifetime, including while its Activity is paused. */
object RnsMulticast {
    private var lock: WifiManager.MulticastLock? = null

    @Synchronized
    fun setEnabled(context: Context, enabled: Boolean) {
        if (enabled) {
            val current = lock ?: run {
                val wifi = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
                wifi.createMulticastLock("huginn-rns-auto").apply {
                    setReferenceCounted(false)
                    lock = this
                }
            }
            if (!current.isHeld) current.acquire()
        } else {
            lock?.let { if (it.isHeld) it.release() }
            lock = null
        }
    }
}

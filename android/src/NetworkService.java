package com.huginn.rustclient;

import android.app.*;
import android.content.Intent;
import android.net.wifi.WifiManager;
import android.os.IBinder;
import android.os.Build;
import android.util.Log;

// Rust owns the connection and requests foreground lifetime only while online.
public final class NetworkService extends Service {
    private static native void ensureClient(String root);
    private WifiManager.MulticastLock multicast;

    @Override public IBinder onBind(Intent intent) { return null; }
    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        HuginnApplication app = (HuginnApplication) getApplication();
        try {
            startForeground(1, sessionNotification());
        } catch (RuntimeException e) {
            app.startFailed();
            stopSelfResult(startId);
            return START_NOT_STICKY;
        }
        if (!app.serviceStarted(this)) return START_NOT_STICKY;
        // A sticky restart can have a null Intent and no Activity. The client
        // thread loads the current profile and restores the multicast setting.
        ensureClient(getFilesDir().getAbsolutePath());
        return START_STICKY;
    }

    private Notification sessionNotification() {
        NotificationManager manager = getSystemService(NotificationManager.class);
        Notification.Builder notification;
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(new NotificationChannel("session",
                    "Подключение", NotificationManager.IMPORTANCE_LOW));
            notification = new Notification.Builder(this, "session");
        } else {
            notification = new Notification.Builder(this).setPriority(Notification.PRIORITY_LOW);
        }
        PendingIntent open = PendingIntent.getActivity(this, 0,
            new Intent(this, HuginnActivity.class), PendingIntent.FLAG_IMMUTABLE);
        return notification
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle("Huginn").setContentText("Работает соединение с Reticulum")
            .setOngoing(true).setContentIntent(open).build();
    }

    void setMulticast(boolean enabled) {
        try {
            if (enabled && multicast == null) {
                WifiManager wifi = getApplicationContext().getSystemService(WifiManager.class);
                if (wifi != null) multicast = wifi.createMulticastLock("Huginn.RNS");
            }
            if (multicast != null && enabled && !multicast.isHeld()) multicast.acquire();
            if (multicast != null && !enabled && multicast.isHeld()) multicast.release();
        } catch (RuntimeException e) {
            Log.w("Huginn", "Cannot change Wi-Fi multicast lock", e);
        }
    }

    @Override public void onDestroy() {
        setMulticast(false);
        ((HuginnApplication) getApplication()).serviceDestroyed(this);
        super.onDestroy();
    }
}

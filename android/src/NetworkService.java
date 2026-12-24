package com.huginn.rustclient;

import android.app.*;
import android.content.Intent;
import android.os.IBinder;
import android.os.Build;

// Rust owns the connection and requests foreground lifetime only while online.
public final class NetworkService extends Service {
    @Override public IBinder onBind(Intent intent) { return null; }
    @Override public int onStartCommand(Intent intent, int flags, int startId) {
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
        startForeground(1, notification
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle("Huginn").setContentText("Работает соединение с Reticulum")
            .setOngoing(true).setContentIntent(open).build());
        return START_NOT_STICKY;
    }
}

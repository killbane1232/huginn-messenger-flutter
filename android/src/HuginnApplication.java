package com.huginn.rustclient;

import android.Manifest;
import android.app.*;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.widget.Toast;
import java.util.UUID;

// Android may recreate the foreground service before any Activity exists.
public final class HuginnApplication extends Application {
    static { System.loadLibrary("huginn_mobile"); }
    private native void initialize();

    @Override public void onCreate() {
        super.onCreate();
        initialize();
    }

    // Keep service transitions on the main looper with the Service callbacks.
    // null means a sticky restart is still waiting for Rust to load the profile.
    private final Handler main = new Handler(Looper.getMainLooper());
    private Boolean enabled;
    private boolean auto, starting, stopping;
    private NetworkService service;

    public void setNetwork(boolean enabled, boolean auto) {
        main.post(() -> {
            this.enabled = enabled;
            this.auto = auto;
            if (enabled) retryNetwork();
            else stopNetwork();
        });
    }

    private void stopNetwork() {
        // A pending start must still call startForeground before stopping.
        if (service != null && !stopping) {
            stopping = true;
            service.stopSelf();
        }
    }

    // Also called on Activity resume if Android previously denied a background start.
    void retryNetwork() {
        if (!Boolean.TRUE.equals(enabled) || starting || stopping) return;
        if (service != null) {
            service.setMulticast(auto);
            return;
        }
        Intent intent = new Intent(this, NetworkService.class);
        starting = true;
        try {
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(intent);
            else startService(intent);
        } catch (RuntimeException e) {
            startFailed();
        }
    }

    void startFailed() {
        starting = false;
        Toast.makeText(this, "Фоновая работа ограничена системой", Toast.LENGTH_LONG).show();
    }

    boolean serviceStarted(NetworkService active) {
        service = active;
        starting = false;
        if (Boolean.FALSE.equals(enabled)) stopNetwork();
        if (stopping) return false;
        service.setMulticast(auto);
        return true;
    }

    void serviceDestroyed(NetworkService previous) {
        if (previous != service) return;
        service = null;
        if (stopping) {
            // A profile switch can reconnect before stopSelf has finished.
            stopping = false;
            retryNetwork();
        }
    }

    static final String SHOW_CHAT = "com.huginn.rustclient.SHOW";
    private static final String MESSAGES = "messages";
    public boolean newMessage(String from, String chat, String preview) {
        NotificationManager manager = getSystemService(NotificationManager.class);
        if (!manager.areNotificationsEnabled()) return false;
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED) return false;
        Notification.Builder notification;
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(new NotificationChannel(MESSAGES,
                "Личные сообщения", NotificationManager.IMPORTANCE_DEFAULT));
            NotificationChannel channel = manager.getNotificationChannel(MESSAGES);
            if (channel == null || channel.getImportance() == NotificationManager.IMPORTANCE_NONE)
                return false;
            notification = new Notification.Builder(this, MESSAGES);
        } else {
            notification = new Notification.Builder(this);
        }
        // Match Activity.getPreferences() for both debug and release package names.
        String activity = HuginnActivity.class.getName();
        String prefix = getPackageName() + ".";
        String prefs = activity.startsWith(prefix) ? activity.substring(prefix.length()) : activity;
        String token = UUID.randomUUID().toString();
        getSharedPreferences(prefs, MODE_PRIVATE).edit().putString("route/" + chat, token).apply();
        Intent show = new Intent(this, HuginnActivity.class).setAction(SHOW_CHAT)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP | Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra("token", token).putExtra("chat", chat);
        PendingIntent open = PendingIntent.getActivity(this, chat.hashCode(), show,
            PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        manager.notify(chat, 2, notification
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setSmallIcon(android.R.drawable.stat_notify_chat)
            .setContentTitle(from).setContentText(preview)
            .setContentIntent(open).setAutoCancel(true).build());
        return true;
    }
}

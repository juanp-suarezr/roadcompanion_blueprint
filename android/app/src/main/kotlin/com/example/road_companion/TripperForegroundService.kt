package com.example.road_companion

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat

/**
 * Servicio en primer plano (ForegroundService tipo connectedDevice) que evita
 * que Android suspenda el proceso de RoadCompanion Blue o retrase el keepalive BLE
 * mientras el usuario utiliza Google Maps o Waze en primer plano.
 */
class TripperForegroundService : Service() {

    companion object {
        const val CHANNEL_ID = "tripper_ble_session_channel"
        const val CHANNEL_NAME = "Sesión Tripper Pod BLE"
        const val NOTIFICATION_ID = 4101

        const val ACTION_START = "com.example.road_companion.action.START_TRIPPER_FOREGROUND"
        const val ACTION_STOP = "com.example.road_companion.action.STOP_TRIPPER_FOREGROUND"

        private const val WAKE_LOCK_TAG = "RoadCompanion:TripperBleSessionWakeLock"

        @Volatile
        var isRunning: Boolean = false
            private set
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            stopSessionAndSelf()
            return START_NOT_STICKY
        }

        try {
            ensureNotificationChannel()
            val notification = buildSessionNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
            acquireWakeLockSafely()
            isRunning = true
        } catch (_: SecurityException) {
            releaseWakeLockSafely()
            isRunning = false
            stopSelf()
        } catch (_: Exception) {
            releaseWakeLockSafely()
            isRunning = false
            stopSelf()
        }

        return START_NOT_STICKY
    }

    override fun onDestroy() {
        stopForegroundCompat()
        releaseWakeLockSafely()
        isRunning = false
        super.onDestroy()
    }

    private fun stopSessionAndSelf() {
        stopForegroundCompat()
        releaseWakeLockSafely()
        isRunning = false
        stopSelf()
    }

    private fun stopForegroundCompat() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Exception) {
            // Ignorar si el servicio ya no estaba en primer plano
        }
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            val existing = manager.getNotificationChannel(CHANNEL_ID)
            if (existing == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    CHANNEL_NAME,
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Mantiene activa la conexión Bluetooth LE con el Royal Enfield Tripper Pod en segundo plano."
                    setShowBadge(false)
                    enableVibration(false)
                    setSound(null, null)
                }
                manager.createNotificationChannel(channel)
            }
        }
    }

    private fun buildSessionNotification(): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val pendingFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentIntent = PendingIntent.getActivity(this, 0, launchIntent, pendingFlags)

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("RoadCompanion Blue activo")
            .setContentText("Enlace con Tripper Pod")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setSilent(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(contentIntent)
            .build()
    }

    private fun acquireWakeLockSafely() {
        try {
            val existing = wakeLock
            if (existing != null && existing.isHeld) {
                return
            }
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            val wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKE_LOCK_TAG).apply {
                setReferenceCounted(false)
            }
            wl.acquire()
            wakeLock = wl
        } catch (_: Exception) {
            // Tolerar restricciones de WakeLock sin interrumpir la sesión BLE
        }
    }

    private fun releaseWakeLockSafely() {
        try {
            val wl = wakeLock
            if (wl != null && wl.isHeld) {
                wl.release()
            }
        } catch (_: Exception) {
            // Ignorar si ya fue liberado
        } finally {
            wakeLock = null
        }
    }
}

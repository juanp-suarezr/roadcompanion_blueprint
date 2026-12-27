package com.example.road_companion

import android.app.Notification
import android.content.Context
import android.service.notification.StatusBarNotification
import java.util.concurrent.ConcurrentHashMap

/**
 * Observador aislado y aditivo para alertas temporales del Tripper Pod
 * (llamadas entrantes y mensajes prioritarios).
 *
 * REGLAS DE SEGURIDAD Y PRIVACIDAD:
 * - Desactivado por defecto (`isEnabled == false`): costo cero y cero efectos cuando el toggle está apagado.
 * - Ignora completamente Google Maps, Waze y paquetes propios para no interferir con la navegación.
 * - No lee, almacena ni transmite textos privados, números telefónicos ni nombres de contactos.
 */
object TripperAlertNotificationObserver {

    private val IGNORED_PACKAGES = setOf(
        NavigationNotificationListenerService.PACKAGE_GOOGLE_MAPS,
        NavigationNotificationListenerService.PACKAGE_WAZE,
        "com.example.road_companion"
    )

    private val PRIORITY_MESSAGE_PACKAGES = setOf(
        "com.whatsapp",
        "com.whatsapp.w4b",
        "org.telegram.messenger",
        "org.telegram.plus",
        "com.google.android.apps.messaging",
        "com.samsung.android.messaging",
        "com.android.mms"
    )

    private const val PREFS_NAME = "restelar_tripper_alerts_prefs"
    private const val KEY_ALERTS_ENABLED = "tripper_alerts_enabled"

    @Volatile
    var isEnabled: Boolean = false

    @Volatile
    var alertListener: ((Map<String, Any?>) -> Unit)? = null

    private val activeCallKeys = ConcurrentHashMap.newKeySet<String>()
    private val lastMessageEventByKey = ConcurrentHashMap<String, Long>()

    fun initFromPrefs(context: Context) {
        val saved = loadSavedEnabled(context)
        if (saved != null) {
            isEnabled = saved
        }
    }

    fun loadSavedEnabled(context: Context): Boolean? {
        return try {
            val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            if (!prefs.contains(KEY_ALERTS_ENABLED)) null else prefs.getBoolean(KEY_ALERTS_ENABLED, false)
        } catch (_: Exception) {
            null
        }
    }

    fun setEnabledAndPersist(context: Context, enabled: Boolean) {
        isEnabled = enabled
        if (!enabled) {
            clearState()
        }
        try {
            val prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            prefs.edit().putBoolean(KEY_ALERTS_ENABLED, enabled).apply()
        } catch (_: Exception) {
            // Tolerar errores de almacenamiento sin afectar la sesión BLE ni la UI
        }
    }

    fun clearState() {
        activeCallKeys.clear()
        lastMessageEventByKey.clear()
    }

    fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (!isEnabled || sbn == null) return
        val listener = alertListener ?: return

        val packageName = sbn.packageName ?: return
        if (IGNORED_PACKAGES.contains(packageName)) return

        val notification = sbn.notification ?: return
        val key = sbn.key ?: "$packageName:${sbn.id}:${sbn.tag ?: ""}"
        val category = notification.category

        // 1. Llamada entrante (teléfono nativo, WhatsApp Call, Telegram Call, etc.)
        val isCallCategory = category == Notification.CATEGORY_CALL
        val isCallTemplate = notification.extras
            ?.getString(Notification.EXTRA_TEMPLATE)
            ?.contains("CallStyle", ignoreCase = true) == true
        val isIncomingCall = isCallCategory || isCallTemplate

        if (isIncomingCall) {
            if (activeCallKeys.add(key)) {
                listener.invoke(
                    hashMapOf(
                        "alertType" to "incoming_call",
                        "id" to key,
                        "packageName" to packageName,
                        "isCleared" to false,
                        "timestamp" to System.currentTimeMillis()
                    )
                )
            }
            return
        }

        // 2. Mensaje prioritario (omitir resúmenes de grupo y notificaciones persistentes)
        if ((notification.flags and Notification.FLAG_GROUP_SUMMARY) != 0) return
        if (sbn.isOngoing) return

        val isMessageCategory = category == Notification.CATEGORY_MESSAGE
        val isKnownMessagingApp = PRIORITY_MESSAGE_PACKAGES.contains(packageName)
        if (!isMessageCategory && !isKnownMessagingApp) return

        val now = System.currentTimeMillis()
        val lastAt = lastMessageEventByKey[key]
        if (lastAt != null && now - lastAt < 3000L) {
            return
        }
        lastMessageEventByKey[key] = now

        listener.invoke(
            hashMapOf(
                "alertType" to "priority_message",
                "id" to "$key:$now",
                "packageName" to packageName,
                "isCleared" to false,
                "timestamp" to now
            )
        )
    }

    fun onNotificationRemoved(sbn: StatusBarNotification?) {
        if (!isEnabled || sbn == null) return
        val packageName = sbn.packageName ?: return
        val key = sbn.key ?: "$packageName:${sbn.id}:${sbn.tag ?: ""}"

        lastMessageEventByKey.remove(key)

        // Si se cerró una llamada entrante activa (contestada o colgada), cerrar la alerta en el Pod
        if (activeCallKeys.remove(key)) {
            alertListener?.invoke(
                hashMapOf(
                    "alertType" to "incoming_call",
                    "id" to key,
                    "packageName" to packageName,
                    "isCleared" to true,
                    "timestamp" to System.currentTimeMillis()
                )
            )
        }
    }
}

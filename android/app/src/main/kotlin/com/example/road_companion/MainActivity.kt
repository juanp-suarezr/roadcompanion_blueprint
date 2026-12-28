package com.example.road_companion

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val CONTROL_CHANNEL = "es.estela/bridge_controls"
    private val EVENT_CHANNEL = "es.estela/navigation_notifications"
    private val FOREGROUND_SERVICE_CHANNEL = "es.estela/tripper_foreground_service"
    private val SHARED_LOCATION_METHOD_CHANNEL = "es.estela/shared_location_intent"
    private val SHARED_LOCATION_EVENT_CHANNEL = "es.estela/shared_location_events"

    @Volatile
    private var pendingSharedText: String? = null
    private var sharedLocationEventSink: EventChannel.EventSink? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        handleIncomingShareIntent(intent, emitImmediately = false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingShareIntent(intent, emitImmediately = true)
    }

    private fun handleIncomingShareIntent(intent: Intent?, emitImmediately: Boolean) {
        if (intent == null) return
        if (intent.action != Intent.ACTION_SEND) return
        val mimeType = intent.type ?: return
        if (!mimeType.startsWith("text/")) return

        val sharedText = intent.getStringExtra(Intent.EXTRA_TEXT)?.trim()
        if (sharedText.isNullOrEmpty()) return

        val subject = intent.getStringExtra(Intent.EXTRA_SUBJECT)?.trim()
        val combined = if (!subject.isNullOrEmpty() && !sharedText.contains(subject, ignoreCase = true)) {
            "$subject\n$sharedText"
        } else {
            sharedText
        }

        val sink = sharedLocationEventSink
        if (emitImmediately && sink != null) {
            runOnUiThread {
                sink.success(combined)
            }
        } else {
            pendingSharedText = combined
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        TripperAlertNotificationObserver.initFromPrefs(this)

        // Canal de control para verificación de permisos y navegación hacia ajustes
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CONTROL_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isNotificationAccessGranted" -> {
                    val granted = NavigationNotificationListenerService.isNotificationAccessGranted(this)
                    result.success(granted)
                }
                "isNotificationListenerConnected" -> {
                    result.success(NavigationNotificationListenerService.isListenerConnected)
                }
                "setSelectedSourcePackage" -> {
                    val pkg = call.argument<String>("packageName")
                    NavigationNotificationListenerService.selectedSourcePackage = pkg
                    NavigationNotificationListenerService.clearCache()
                    NavigationNotificationListenerService.syncActiveNotificationsForCurrentSelection()
                    result.success(true)
                }
                "syncActiveNotifications" -> {
                    NavigationNotificationListenerService.syncActiveNotificationsForCurrentSelection()
                    result.success(true)
                }
                "getSelectedSourcePackage" -> {
                    result.success(NavigationNotificationListenerService.selectedSourcePackage)
                }
                "openNotificationAccessSettings" -> {
                    try {
                        val intent = NavigationNotificationListenerService.createSettingsIntent(this)
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("INTENT_ERROR", e.localizedMessage, null)
                    }
                }
                "clearCache" -> {
                    NavigationNotificationListenerService.clearCache()
                    result.success(true)
                }
                "launchUrl" -> {
                    val urlString = call.argument<String>("url")
                    if (urlString != null) {
                        try {
                            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(urlString)).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("ACTIVITY_NOT_FOUND", e.localizedMessage, null)
                        }
                    } else {
                        result.error("INVALID_URL", "URL requerida", null)
                    }
                }
                "startTripperGattServer" -> {
                    val res = TripperGattServerManager.startGattServer(this)
                    result.success(res)
                }
                "stopTripperGattServer" -> {
                    TripperGattServerManager.stopGattServer()
                    result.success(true)
                }
                "isTripperGattServerRunning" -> {
                    result.success(TripperGattServerManager.isServerRunning())
                }
                "getAppBuildInfo" -> {
                    result.success(
                        mapOf(
                            "buildTimestamp" to BuildConfig.BUILD_TIME,
                            "buildType" to if (BuildConfig.DEBUG) "DEBUG" else "RELEASE"
                        )
                    )
                }
                "setTripperAlertsEnabled" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    TripperAlertNotificationObserver.setEnabledAndPersist(this, enabled)
                    result.success(true)
                }
                "getTripperAlertsEnabled" -> {
                    result.success(TripperAlertNotificationObserver.loadSavedEnabled(this))
                }
                "isIgnoringBatteryOptimizations" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                        result.success(pm?.isIgnoringBatteryOptimizations(packageName) == true)
                    } else {
                        result.success(true)
                    }
                }
                "requestIgnoreBatteryOptimizations" -> {
                    try {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                            if (pm?.isIgnoringBatteryOptimizations(packageName) == true) {
                                result.success(true)
                            } else {
                                val directIntent = Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName")
                                )
                                try {
                                    startActivity(directIntent)
                                    result.success(true)
                                } catch (_: Exception) {
                                    try {
                                        startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                                        result.success(true)
                                    } catch (_: Exception) {
                                        val appSettings = Intent(
                                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                            Uri.parse("package:$packageName")
                                        )
                                        startActivity(appSettings)
                                        result.success(true)
                                    }
                                }
                            }
                        } else {
                            result.success(true)
                        }
                    } catch (e: Exception) {
                        result.error("BATTERY_INTENT_ERROR", e.localizedMessage, null)
                    }
                }
                "openBluetoothSettings" -> {
                    try {
                        startActivity(Intent(Settings.ACTION_BLUETOOTH_SETTINGS))
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("BT_INTENT_ERROR", e.localizedMessage, null)
                    }
                }
                "openAppSettings" -> {
                    try {
                        val appSettings = Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:$packageName")
                        )
                        startActivity(appSettings)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("APP_SETTINGS_ERROR", e.localizedMessage, null)
                    }
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        // Canal de eventos reactivo para la transmisión de notificaciones en tiempo real
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    NavigationNotificationListenerService.notificationListener = { payload ->
                        runOnUiThread {
                            events?.success(payload)
                        }
                    }
                    NavigationNotificationListenerService.syncActiveNotificationsForCurrentSelection()
                }

                override fun onCancel(arguments: Any?) {
                    NavigationNotificationListenerService.notificationListener = null
                }
            }
        )

        // Canal de eventos independiente para alertas temporales del Tripper Pod (llamadas/mensajes)
        val TRIPPER_ALERTS_EVENT_CHANNEL = "es.estela/tripper_alerts"
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, TRIPPER_ALERTS_EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    TripperAlertNotificationObserver.alertListener = { payload ->
                        runOnUiThread {
                            events?.success(payload)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    TripperAlertNotificationObserver.alertListener = null
                }
            }
        )

        // Canal de eventos para el servidor GATT local del Tripper Pod
        val GATT_SERVER_EVENT_CHANNEL = "es.estela/tripper_gatt_server_events"
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, GATT_SERVER_EVENT_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    TripperGattServerManager.onDataReceivedListener = { hex, address ->
                        runOnUiThread {
                            events?.success(mapOf("type" to "data", "hex" to hex, "address" to address))
                        }
                    }
                    TripperGattServerManager.onConnectionStateListener = { state, address ->
                        runOnUiThread {
                            events?.success(mapOf("type" to "connection", "state" to state, "address" to address))
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    TripperGattServerManager.onDataReceivedListener = null
                    TripperGattServerManager.onConnectionStateListener = null
                }
            }
        )

        // Canal dedicado para controlar el ForegroundService BLE del Tripper Pod
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FOREGROUND_SERVICE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "startForegroundSession" -> {
                    try {
                        val intent = Intent(applicationContext, TripperForegroundService::class.java).apply {
                            action = TripperForegroundService.ACTION_START
                        }
                        ContextCompat.startForegroundService(applicationContext, intent)
                        result.success(
                            mapOf(
                                "success" to true,
                                "message" to "TripperForegroundService iniciado."
                            )
                        )
                    } catch (e: SecurityException) {
                        result.success(
                            mapOf(
                                "success" to false,
                                "message" to "Permiso insuficiente para iniciar ForegroundService: ${e.localizedMessage}"
                            )
                        )
                    } catch (e: Exception) {
                        result.success(
                            mapOf(
                                "success" to false,
                                "message" to "No se pudo iniciar ForegroundService: ${e.localizedMessage}"
                            )
                        )
                    }
                }
                "stopForegroundSession" -> {
                    try {
                        val stopIntent = Intent(applicationContext, TripperForegroundService::class.java).apply {
                            action = TripperForegroundService.ACTION_STOP
                        }
                        if (TripperForegroundService.isRunning) {
                            try {
                                applicationContext.startService(stopIntent)
                            } catch (_: Exception) {
                                applicationContext.stopService(stopIntent)
                            }
                        } else {
                            applicationContext.stopService(stopIntent)
                        }
                        result.success(
                            mapOf(
                                "success" to true,
                                "message" to "TripperForegroundService detenido."
                            )
                        )
                    } catch (e: Exception) {
                        result.success(
                            mapOf(
                                "success" to false,
                                "message" to "Aviso al detener ForegroundService: ${e.localizedMessage}"
                            )
                        )
                    }
                }
                else -> {
                    result.notImplemented()
                }
            }
        }

        // Canales dedicados para recibir ubicaciones compartidas (cold start + background)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, SHARED_LOCATION_METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeInitialSharedText" -> {
                        val initial = pendingSharedText
                        pendingSharedText = null
                        result.success(initial)
                    }
                    else -> result.notImplemented()
                }
            }

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, SHARED_LOCATION_EVENT_CHANNEL)
            .setStreamHandler(
                object : EventChannel.StreamHandler {
                    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                        sharedLocationEventSink = events
                        val pending = pendingSharedText
                        if (pending != null && events != null) {
                            pendingSharedText = null
                            runOnUiThread {
                                events.success(pending)
                            }
                        }
                    }

                    override fun onCancel(arguments: Any?) {
                        sharedLocationEventSink = null
                    }
                }
            )
    }
}

import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let controlChannelName = "es.estela/bridge_controls"
  private let sharedLocationMethodChannelName = "es.estela/shared_location_intent"
  private let sharedLocationEventChannelName = "es.estela/shared_location_events"
  private let appGroupId = "group.com.taytech.restelar.share"
  private let sharedTextKey = "pending_shared_location_text"

  private var sharedLocationEventSink: FlutterEventSink?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.applicationRegistrar.messenger()

    // Canal de control compatible con iOS (evita MissingPluginException en métodos Android)
    let controlChannel = FlutterMethodChannel(
      name: controlChannelName,
      binaryMessenger: messenger
    )
    controlChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "launchUrl":
        if let args = call.arguments as? [String: Any],
           let urlString = args["url"] as? String,
           let url = URL(string: urlString) {
          DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:]) { success in
              result(success)
            }
          }
        } else {
          result(false)
        }
      case "openAppSettings":
        if let url = URL(string: UIApplication.openSettingsURLString) {
          DispatchQueue.main.async {
            UIApplication.shared.open(url, options: [:]) { success in
              result(success)
            }
          }
        } else {
          result(false)
        }
      case "getAppBuildInfo":
        #if DEBUG
        let buildType = "DEBUG"
        #else
        let buildType = "RELEASE"
        #endif
        let buildTimestampMs = Int(Date().timeIntervalSince1970 * 1000)
        result([
          "buildTimestamp": buildTimestampMs,
          "buildType": buildType,
        ])
      case "isIgnoringBatteryOptimizations":
        // No aplica en iOS
        result(true)
      case "requestIgnoreBatteryOptimizations":
        result(true)
      case "isNotificationAccessGranted",
           "isNotificationListenerConnected",
           "openNotificationAccessSettings",
           "startTripperGattServer",
           "stopTripperGattServer",
           "isTripperGattServerRunning",
           "openBluetoothSettings":
        // Exclusivos de Android (no existen en iOS)
        result(false)
      case "setTripperAlertsEnabled",
           "setSelectedSourcePackage",
           "syncActiveNotifications",
           "clearCache":
        result(true)
      case "getTripperAlertsEnabled",
           "getSelectedSourcePackage":
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Canales de recepción para Share Extension en iOS (restelar://share)
    let sharedMethodChannel = FlutterMethodChannel(
      name: sharedLocationMethodChannelName,
      binaryMessenger: messenger
    )
    sharedMethodChannel.setMethodCallHandler { [weak self] call, result in
      if call.method == "consumeInitialSharedText" {
        result(self?.consumeSharedTextFromAppGroup())
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let sharedEventChannel = FlutterEventChannel(
      name: sharedLocationEventChannelName,
      binaryMessenger: messenger
    )
    sharedEventChannel.setStreamHandler(SharedLocationStreamHandler { [weak self] sink in
      self?.sharedLocationEventSink = sink
      if let pending = self?.consumeSharedTextFromAppGroup(), !pending.isEmpty {
        sink?(pending)
      }
    })
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if url.scheme?.lowercased() == "restelar" {
      if let text = consumeSharedTextFromAppGroup(), !text.isEmpty {
        DispatchQueue.main.async { [weak self] in
          self?.sharedLocationEventSink?(text)
        }
      }
      return true
    }
    return super.application(app, open: url, options: options)
  }

  private func consumeSharedTextFromAppGroup() -> String? {
    guard let defaults = UserDefaults(suiteName: appGroupId) else { return nil }
    let text = defaults.string(forKey: sharedTextKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let valid = text, !valid.isEmpty {
      defaults.removeObject(forKey: sharedTextKey)
      defaults.synchronize()
      return valid
    }
    return nil
  }
}

private final class SharedLocationStreamHandler: NSObject, FlutterStreamHandler {
  private let onSinkChanged: (FlutterEventSink?) -> Void

  init(onSinkChanged: @escaping (FlutterEventSink?) -> Void) {
    self.onSinkChanged = onSinkChanged
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    onSinkChanged(events)
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    onSinkChanged(nil)
    return nil
  }
}

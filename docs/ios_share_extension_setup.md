# Configuración de Share Extension en iOS (REstelar)

Guía paso a paso para habilitar **"Compartir ubicación → REstelar"** desde Google Maps, Waze o WhatsApp cuando compiles el proyecto en Xcode para iOS, reutilizando exactamente los mismos canales Flutter (`es.estela/shared_location_intent` y `es.estela/shared_location_events`) que ya funcionan en Android.

---

## 1. Crear el App Group compartido (Runner + Share Extension)

1. Abre `ios/Runner.xcworkspace` en **Xcode**.
2. Selecciona el target **Runner** → pestaña **Signing & Capabilities** → **`+ Capability`** → **App Groups**.
3. Crea o selecciona el grupo:
   - `group.com.taytech.restelar.share`
4. Asegúrate de agregar este **mismo App Group** al target de la Share Extension en el paso siguiente.

---

## 2. Agregar el target de Share Extension en Xcode

1. Menú **File → New → Target...**
2. Selecciona **iOS → Share Extension** → **Next**.
3. Configura:
   - **Product Name:** `ShareExtension`
   - **Bundle Identifier:** `<tu-bundle-id>.ShareExtension` (ej. `com.taytech.restelar.ShareExtension`)
   - **Language:** `Swift`
4. Acepta activar el esquema cuando Xcode pregunte.
5. Selecciona el nuevo target **ShareExtension** → **Signing & Capabilities** → **`+ Capability`** → **App Groups** → activa `group.com.taytech.restelar.share`.
6. Verifica que **Deployment Target (iOS)** coincida con el del target **Runner**.

---

## 3. Configurar `ShareExtension/Info.plist`

Reemplaza `NSExtensionActivationRule` para aceptar texto plano y URLs (Google Maps, Waze, WhatsApp):

```xml
<key>NSExtension</key>
<dict>
    <key>NSExtensionAttributes</key>
    <dict>
        <key>NSExtensionActivationRule</key>
        <dict>
            <key>NSExtensionActivationSupportsText</key>
            <true/>
            <key>NSExtensionActivationSupportsWebURLWithMaxCount</key>
            <integer>1</integer>
        </dict>
    </dict>
    <key>NSExtensionMainStoryboard</key>
    <string>MainInterface</string>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.share-services</string>
</dict>
```

---

## 4. Registrar URL Scheme en `ios/Runner/Info.plist`

Permite que la extensión abra automáticamente la app principal **REstelar**:

```xml
<key>CFBundleURLTypes</key>
<array>
    <dict>
        <key>CFBundleTypeRole</key>
        <string>Editor</string>
        <key>CFBundleURLName</key>
        <string>com.taytech.restelar.share</string>
        <key>CFBundleURLSchemes</key>
        <array>
            <string>restelar</string>
        </array>
    </dict>
</array>
```

---

## 5. Implementar `ShareExtension/ShareViewController.swift`

Guarda el texto/URL compartido en `UserDefaults(suiteName:)` y abre `restelar://share`:

```swift
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let appGroupId = "group.com.taytech.restelar.share"
    private let sharedTextKey = "pending_shared_location_text"

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        extractSharedContent { [weak self] text in
            guard let self = self else { return }
            if let value = text?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
                let defaults = UserDefaults(suiteName: self.appGroupId)
                defaults?.set(value, forKey: self.sharedTextKey)
                defaults?.synchronize()
                self.openHostApp()
            }
            self.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
    }

    private func extractSharedContent(completion: @escaping (String?) -> Void) {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let attachments = item.attachments else {
            completion(nil)
            return
        }

        for provider in attachments {
            if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) { data, _ in
                    let urlString = (data as? URL)?.absoluteString ?? (data as? String)
                    DispatchQueue.main.async { completion(urlString) }
                }
                return
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { data, _ in
                    DispatchQueue.main.async { completion(data as? String) }
                }
                return
            }
        }
        completion(nil)
    }

    private func openHostApp() {
        guard let url = URL(string: "restelar://share") else { return }
        var responder: UIResponder? = self
        while responder != nil {
            if let app = responder as? UIApplication {
                app.open(url, options: [:], completionHandler: nil)
                break
            }
            responder = responder?.next
        }
    }
}
```

---

## 6. Conectar `ios/Runner/AppDelegate.swift` con los canales Flutter existentes

En `AppDelegate.swift`:
1. Crea `FlutterMethodChannel(name: "es.estela/shared_location_intent", ...)` respondiendo a `"consumeInitialSharedText"` leyendo y limpiando `UserDefaults(suiteName: "group.com.taytech.restelar.share")?.string(forKey: "pending_shared_location_text")`.
2. Crea `FlutterEventChannel(name: "es.estela/shared_location_events", ...)` para emitir el texto en caliente dentro de `application(_:open:options:)` cuando la URL sea `restelar://share`.
3. En Dart no se requiere ningún cambio adicional: `SharedLocationIntentService` y `SharedLocationParser` procesarán el destino y abrirán automáticamente el mapa interno.

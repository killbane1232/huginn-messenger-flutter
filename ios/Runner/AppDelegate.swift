import Flutter
import UIKit
import QuickLook

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HuginnPlatform") else { return }
    let channel = FlutterMethodChannel(
      name: "com.example.huginn_messenger/platform",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "openFile" || call.method == "exportFile" {
        guard let self else {
          result(FlutterError(code: "NO_WINDOW", message: "Window unavailable", details: nil))
          return
        }
        self.presentAttachment(call, result)
        return
      }
      guard call.method == "openUrl" else {
        result(FlutterMethodNotImplemented)
        return
      }
      guard let arguments = call.arguments as? [String: Any],
            let address = arguments["url"] as? String,
            let url = URL(string: address),
            let scheme = url.scheme,
            ["https", "http", "mailto"].contains(scheme) else {
        result(false)
        return
      }
      UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
    }
  }

  private var exportReply: FlutterResult?
  private var previewSource: AttachmentSource?

  private func presentAttachment(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    guard let arguments = call.arguments as? [String: Any],
          let path = arguments["path"] as? String,
          FileManager.default.isReadableFile(atPath: path),
          let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
          var presenter = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
      result(FlutterError(code: "NO_FILE", message: "Cannot open the attachment", details: nil))
      return
    }
    while let next = presenter.presentedViewController { presenter = next }
    let file = URL(fileURLWithPath: path)
    if call.method == "exportFile" {
      guard exportReply == nil else {
        result(FlutterError(code: "EXPORT_BUSY", message: "Export in progress", details: nil))
        return
      }
      exportReply = result
      let picker = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
      picker.delegate = self
      presenter.present(picker, animated: true)
      return
    }
    if QLPreviewController.canPreview(file as NSURL) {
      let preview = QLPreviewController()
      let source = AttachmentSource(file)
      // QLPreviewController only holds a weak reference to its data source.
      previewSource = source
      preview.dataSource = source
      presenter.present(preview, animated: true) { result(true) }
    } else {
      let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
      sheet.popoverPresentationController?.sourceView = presenter.view
      sheet.popoverPresentationController?.sourceRect = CGRect(
        x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
      presenter.present(sheet, animated: true) { result(true) }
    }
  }
}

extension AppDelegate: UIDocumentPickerDelegate {
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    let reply = exportReply
    exportReply = nil
    reply?(urls.first?.absoluteString)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    let reply = exportReply
    exportReply = nil
    reply?(nil)
  }
}

private final class AttachmentSource: NSObject, QLPreviewControllerDataSource {
  let file: URL
  init(_ file: URL) { self.file = file }
  func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
  func previewController(
    _ controller: QLPreviewController, previewItemAt index: Int
  ) -> QLPreviewItem { file as NSURL }
}

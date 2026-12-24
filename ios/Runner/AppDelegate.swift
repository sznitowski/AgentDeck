import Flutter
import UIKit
import UserNotifications

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let push = AgentDeckPushBridge()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    // Set after super (which may install its own delegate) but before launch
    // returns, so a notification tap that launched the app is delivered.
    UNUserNotificationCenter.current().delegate = push
    return launched
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "AgentDeckPushBridge") {
      push.attach(messenger: registrar.messenger())
    }
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    push.didRegister(deviceToken: deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    push.didFailToRegister(error: error)
    super.application(application, didFailToRegisterForRemoteNotificationsWithError: error)
  }
}

/// Native side of the `agentdeck/push` channel
/// (lib/features/notifications/infrastructure/method_channel_push_notification_service.dart).
/// Handles notification permission, APNs registration/renewal, foreground
/// presentation and taps. Alert pushes only: no background modes are used.
final class AgentDeckPushBridge: NSObject, UNUserNotificationCenterDelegate {
  private var channel: FlutterMethodChannel?
  private var deviceToken: String?
  private var tokenWaiters: [FlutterResult] = []
  private var pendingTap: [String: Any]?

  func attach(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "agentdeck/push", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = channel
    // The relay sets a badge with every alert: opening the app clears it.
    NotificationCenter.default.addObserver(
      self, selector: #selector(clearBadge), name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  @objc private func clearBadge() {
    DispatchQueue.main.async { UIApplication.shared.applicationIconBadgeNumber = 0 }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "getAuthorizationStatus":
      currentStatus { result($0) }
    case "requestAuthorization":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
        if granted {
          DispatchQueue.main.async { UIApplication.shared.registerForRemoteNotifications() }
        }
        self.currentStatus { result($0) }
      }
    case "getDeviceToken":
      requestToken(result: result)
    case "getAppInfo":
      let info = Bundle.main.infoDictionary ?? [:]
      result([
        "bundleId": Bundle.main.bundleIdentifier ?? "",
        "appVersion": (info["CFBundleShortVersionString"] as? String) ?? "0.0.0",
        "buildNumber": (info["CFBundleVersion"] as? String) ?? "0",
        "apnsEnvironment": AgentDeckPushBridge.apnsEnvironment(),
      ])
    case "getInitialNotification":
      result(pendingTap)
      pendingTap = nil
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func currentStatus(_ completion: @escaping (String) -> Void) {
    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let status: String
      switch settings.authorizationStatus {
      case .notDetermined: status = "notDetermined"
      case .denied: status = "denied"
      case .authorized: status = "authorized"
      case .provisional: status = "provisional"
      case .ephemeral: status = "authorized"
      @unknown default: status = "unknown"
      }
      DispatchQueue.main.async { completion(status) }
    }
  }

  /// Returns the cached token, or asks iOS for one when notifications are
  /// allowed. Apple recommends registering on every launch; the token is
  /// usually cached by iOS and returned quickly.
  private func requestToken(result: @escaping FlutterResult) {
    if let token = deviceToken {
      result(token)
      return
    }
    currentStatus { status in
      guard status == "authorized" || status == "provisional" else {
        result(nil)
        return
      }
      self.tokenWaiters.append(result)
      UIApplication.shared.registerForRemoteNotifications()
      DispatchQueue.main.asyncAfter(deadline: .now() + 15) {
        // No answer from APNs in time (offline, simulator): give up quietly.
        let waiters = self.tokenWaiters
        self.tokenWaiters.removeAll()
        waiters.forEach { $0(nil) }
      }
    }
  }

  func didRegister(deviceToken data: Data) {
    let token = data.map { String(format: "%02x", $0) }.joined()
    let changed = token != deviceToken
    deviceToken = token
    let waiters = tokenWaiters
    tokenWaiters.removeAll()
    waiters.forEach { $0(token) }
    if changed {
      channel?.invokeMethod("onToken", arguments: token)
    }
  }

  func didFailToRegister(error: Error) {
    let waiters = tokenWaiters
    tokenWaiters.removeAll()
    waiters.forEach { $0(nil) }
    channel?.invokeMethod("onRegistrationError", arguments: error.localizedDescription)
  }

  private static func dartPayload(_ content: UNNotificationContent) -> [String: Any] {
    var payload: [String: Any] = ["title": content.title, "body": content.body]
    if let meta = content.userInfo["agentdeck"] as? [String: Any] {
      payload["agentdeck"] = meta
    }
    return payload
  }

  // Foreground: show the banner and let Dart refresh its state.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    channel?.invokeMethod("onForegroundNotification", arguments: AgentDeckPushBridge.dartPayload(notification.request.content))
    completionHandler([.banner, .list, .sound])
  }

  // Tap: kept for a cold start (Dart asks via getInitialNotification) and sent live.
  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let payload = AgentDeckPushBridge.dartPayload(response.notification.request.content)
    pendingTap = payload
    channel?.invokeMethod("onNotificationTap", arguments: payload)
    completionHandler()
  }

  /// "sandbox" for development-signed builds, "production" otherwise.
  /// App Store and TestFlight builds carry no embedded.mobileprovision.
  static func apnsEnvironment() -> String {
    guard
      let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
      let data = try? Data(contentsOf: url),
      let text = String(data: data, encoding: .isoLatin1),
      let start = text.range(of: "<?xml"),
      let end = text.range(of: "</plist>"),
      let plistData = String(text[start.lowerBound..<end.upperBound]).data(using: .isoLatin1),
      let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil) as? [String: Any],
      let entitlements = plist["Entitlements"] as? [String: Any],
      let aps = entitlements["aps-environment"] as? String
    else {
      return "production"
    }
    return aps == "development" ? "sandbox" : "production"
  }
}

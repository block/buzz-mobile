import Flutter
import UIKit
import app_links

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene,
      let appDelegate = UIApplication.shared.delegate as? AppDelegate
    else {
      preconditionFailure("Buzz expects one window scene and its AppDelegate.")
    }
    let window = UIWindow(windowScene: windowScene)
    let root = BuzzRootController(surface: appDelegate.makeFlutterViewController())
    window.rootViewController = root
    self.window = window
    window.makeKeyAndVisible()

    super.scene(scene, willConnectTo: session, options: connectionOptions)

    // app_links 6 uses UIApplicationDelegate callbacks. With UIScene, launch
    // URLs arrive here instead; warm links still use Flutter's forwarding.
    // Save the launch URL in the plugin before Dart subscribes to its stream.
    if let url = connectionOptions.urlContexts.first?.url {
      // A quick action link is for this bridge, not Dart.
      if !HomeScreenShortcuts.shared.open(url) {
        AppLinks.shared.handleLink(url: url)
      }
    } else if let url = connectionOptions.userActivities
      .first(where: { $0.activityType == NSUserActivityTypeBrowsingWeb })?.webpageURL {
      AppLinks.shared.handleLink(url: url)
    }
    if let item = connectionOptions.shortcutItem {
      HomeScreenShortcuts.shared.handle(item)
    }
  }

  override func sceneDidDisconnect(_ scene: UIScene) {
    super.sceneDidDisconnect(scene)
    // iOS may connect a new scene later in this process. Like a scene that
    // made its own engine, this one's engine goes with it, and the next
    // scene, or background work that comes first, starts a fresh one.
    window = nil
    (UIApplication.shared.delegate as? AppDelegate)?.discardEngine()
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    let links = URLContexts.filter { !HomeScreenShortcuts.shared.open($0.url) }
    if !links.isEmpty {
      super.scene(scene, openURLContexts: links)
    }
  }

  override func windowScene(
    _ windowScene: UIWindowScene,
    performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    if HomeScreenShortcuts.shared.handle(shortcutItem) {
      completionHandler(true)
    } else {
      super.windowScene(windowScene, performActionFor: shortcutItem, completionHandler: completionHandler)
    }
  }
}

/// A stable presenter for the scene. The engine's view can move directly
/// between two visible containers without replacing the window's root.
final class BuzzRootController: UIViewController {
  let surface: BuzzFlutterViewController
  var presentingProfile = false
  override var shouldAutomaticallyForwardAppearanceMethods: Bool { !presentingProfile }
  override var childForStatusBarHidden: UIViewController? { surface }
  override var childForStatusBarStyle: UIViewController? { surface }

  init(surface: BuzzFlutterViewController) {
    self.surface = surface
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidLoad() {
    super.viewDidLoad()
    attachSurface(to: self)
  }

  func attachSurface(to destination: UIViewController, below cover: UIView? = nil) {
    guard surface.parent !== destination else { return }
    if surface.parent != nil {
      surface.willMove(toParent: nil)
      surface.view.removeFromSuperview()
      surface.removeFromParent()
    }
    destination.addChild(surface)
    if let cover {
      destination.view.insertSubview(surface.view, belowSubview: cover)
    } else {
      destination.view.addSubview(surface.view)
    }
    surface.view.frame = destination.view.bounds
    surface.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    surface.didMove(toParent: destination)
    destination.view.setNeedsLayout()
  }
}

/// Handles composer image paste and scanner status-bar visibility.
class BuzzFlutterViewController: FlutterViewController {
  private var imagePasteChannel: FlutterMethodChannel?
  private var pasteSession: Int?

  func configureImagePaste(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "buzz/composerPaste", binaryMessenger: messenger)
    _ = BuzzFlutterViewController.installKeyboardPasteOnce
    imagePasteChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "focus" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self?.pasteSession = call.arguments as? Int
      result(nil)
    }
  }

  // The keyboard asks Flutter's first responder directly. Its string-only
  // check stops image paste before UIKit can walk the responder chain.
  private static let installKeyboardPasteOnce: Void = {
    guard let type = NSClassFromString("FlutterTextInputView") as? UIView.Type,
      let canPerform = class_getInstanceMethod(type, #selector(UIResponder.canPerformAction(_:withSender:))),
      let paste = class_getInstanceMethod(type, #selector(UIResponder.paste(_:))),
      canPerform != class_getInstanceMethod(UIView.self, method_getName(canPerform)),
      paste != class_getInstanceMethod(UIView.self, method_getName(paste))
    else { return }

    typealias CanPerform = @convention(c) (UIView, Selector, Selector, AnyObject?) -> Bool
    typealias Paste = @convention(c) (UIView, Selector, AnyObject?) -> Void
    let originalCanPerform = unsafeBitCast(method_getImplementation(canPerform), to: CanPerform.self)
    let originalPaste = unsafeBitCast(method_getImplementation(paste), to: Paste.self)
    let canSelector = method_getName(canPerform)
    let pasteSelector = method_getName(paste)
    let canBlock: @convention(block) (UIView, Selector, AnyObject?) -> Bool = { view, action, sender in
      originalCanPerform(view, canSelector, action, sender)
        || (action == pasteSelector && imageTarget(for: view) != nil)
    }
    let pasteBlock: @convention(block) (UIView, AnyObject?) -> Void = { view, sender in
      guard let target = imageTarget(for: view), let session = target.pasteSession else {
        originalPaste(view, pasteSelector, sender)
        return
      }
      let provider = UIPasteboard.general.itemProviders.first {
        $0.hasItemConformingToTypeIdentifier("public.image")
      }
      KeyboardPasteImage.load(provider) { [weak target] data in
        guard let target, target.pasteSession == session else { return }
        // Empty bytes use the composer's existing unreadable-image error.
        target.imagePasteChannel?.invokeMethod("image", arguments: [
          "session": session, "bytes": FlutterStandardTypedData(bytes: data ?? Data()),
        ])
      }
    }
    method_setImplementation(paste, imp_implementationWithBlock(pasteBlock))
    method_setImplementation(canPerform, imp_implementationWithBlock(canBlock))
  }()

  private static func imageTarget(for view: UIView) -> BuzzFlutterViewController? {
    guard view.isFirstResponder,
      let root = view.window?.rootViewController as? BuzzRootController,
      root.surface.pasteSession != nil,
      !UIPasteboard.general.hasStrings, UIPasteboard.general.hasImages
    else { return nil }
    return root.surface
  }

  private var scannerHidesStatusBar = false

  override var prefersStatusBarHidden: Bool {
    scannerHidesStatusBar || super.prefersStatusBarHidden
  }

  override var preferredStatusBarUpdateAnimation: UIStatusBarAnimation {
    UIAccessibility.isReduceMotionEnabled ? .none : .fade
  }

  func setScannerStatusBarHidden(_ hidden: Bool) {
    guard scannerHidesStatusBar != hidden else { return }
    scannerHidesStatusBar = hidden
    UIView.animate(
      withDuration: UIAccessibility.isReduceMotionEnabled ? 0 : 0.23,
      delay: 0,
      options: [.beginFromCurrentState, .curveEaseInOut]
    ) {
      self.setNeedsStatusBarAppearanceUpdate()
    }
  }
}

/// Keep the channel copy within the image loader's 20 MiB response budget.
enum KeyboardPasteImage {
  static let byteLimit = 20 * 1024 * 1024

  static func load(_ provider: NSItemProvider?, completion: @escaping (Data?) -> Void) {
    func deliver(_ data: Data?) {
      let bounded = data.flatMap { $0.count <= byteLimit ? $0 : nil }
      DispatchQueue.main.async { completion(bounded) }
    }
    guard let provider else { return deliver(nil) }
    // Preserve the original encoding, including animated images.
    let types = [
      "public.png", "public.jpeg", "public.heic", "public.heif",
      "org.webmproject.webp", "com.compuserve.gif",
    ]
    if let type = types.first(where: provider.registeredTypeIdentifiers.contains) {
      provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
        deliver(data)
      }
    } else {
      provider.loadObject(ofClass: UIImage.self) { object, _ in
        guard let image = object as? UIImage else { return deliver(nil) }
        DispatchQueue.global(qos: .userInitiated).async {
          deliver(image.pngData())
        }
      }
    }
  }
}

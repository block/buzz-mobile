import Flutter
import UIKit

final class NativeSearchFieldFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments args: Any?) -> FlutterPlatformView {
    NativeSearchField(frame: frame, id: id, messenger: messenger, options: args as? [String: Any])
  }
}

private final class NativeSearchField: NSObject, FlutterPlatformView, UISearchBarDelegate {
  private let bar: UISearchBar
  private let channel: FlutterMethodChannel

  init(frame: CGRect, id: Int64, messenger: FlutterBinaryMessenger, options: [String: Any]?) {
    bar = UISearchBar(frame: frame)
    channel = FlutterMethodChannel(name: "buzz/search/\(id)", binaryMessenger: messenger)
    super.init()

    // The tab already supplies the header background. UIKit owns the field,
    // its accessories and the transition to the cancel control.
    bar.searchBarStyle = .minimal
    bar.placeholder = "Search"
    bar.text = options?["text"] as? String
    bar.delegate = self
    applyTheme(options?["dark"])
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      switch call.method {
      case "focus":
        if let query = call.arguments as? String { self.bar.text = query }
        self.bar.searchTextField.becomeFirstResponder()
      case "dismiss": self.bar.endEditing(true)
      case "theme": self.applyTheme(call.arguments)
      default: return result(FlutterMethodNotImplemented)
      }
      result(nil)
    }
  }

  deinit { channel.setMethodCallHandler(nil) }

  func view() -> UIView { bar }

  private func applyTheme(_ dark: Any?) {
    bar.overrideUserInterfaceStyle = dark as? Bool == true ? .dark : .light
  }

  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    channel.invokeMethod("changed", arguments: searchText)
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    channel.invokeMethod("submitted", arguments: searchBar.text ?? "")
    searchBar.endEditing(true)
  }

  func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
    // Keep the query and results. The field's own clear button clears text.
    searchBar.endEditing(true)
  }

  func searchBarTextDidBeginEditing(_ searchBar: UISearchBar) { setEditing(true) }
  func searchBarTextDidEndEditing(_ searchBar: UISearchBar) { setEditing(false) }

  private func setEditing(_ active: Bool) {
    guard !UIAccessibility.isReduceMotionEnabled else {
      bar.setShowsCancelButton(active, animated: false)
      return
    }
    // Match the search filter reveal while UIKit lays out its own cancel control.
    UIView.animate(withDuration: 0.22, delay: 0,
                   options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction]) {
      self.bar.setShowsCancelButton(active, animated: true)
      self.bar.layoutIfNeeded()
    }
  }
}

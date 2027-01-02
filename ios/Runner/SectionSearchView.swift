import Flutter
import UIKit

@available(iOS 26.0, *)
final class SectionSearchView: NSObject, FlutterPlatformView, UISearchResultsUpdating, UISearchControllerDelegate {
  private let content = UIViewController()
  private let navigation: UINavigationController
  private let search = UISearchController(searchResultsController: nil)
  private let channel: FlutterMethodChannel
  private let host = UIView()

  init(frame: CGRect, id: Int64, messenger: FlutterBinaryMessenger, parent: UIViewController?, query: String, dark: Bool) {
    navigation = UINavigationController(rootViewController: content)
    channel = FlutterMethodChannel(name: "buzz/section_search/\(id)", binaryMessenger: messenger)
    super.init()
    host.frame = frame
    content.definesPresentationContext = true
    content.view.backgroundColor = .clear
    search.obscuresBackgroundDuringPresentation = false
    search.hidesNavigationBarDuringPresentation = false
    search.searchBar.text = query
    search.searchResultsUpdater = self
    search.delegate = self
    applyAppearance(dark)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "dark":
        self?.applyAppearance(call.arguments as? Bool == true)
      case "dismissKeyboard":
        self?.search.searchBar.searchTextField.resignFirstResponder()
      default:
        result(FlutterMethodNotImplemented)
        return
      }
      result(nil)
    }
    let item = content.navigationItem
    item.searchController = search
    item.preferredSearchBarPlacement = .integrated
    item.searchBarPlacementAllowsToolbarIntegration = true
    item.hidesSearchBarWhenScrolling = false
    content.toolbarItems = [item.searchBarPlacementBarButtonItem]
    navigation.setNavigationBarHidden(true, animated: false)
    navigation.setToolbarHidden(false, animated: false)
    parent?.addChild(navigation)
    navigation.view.backgroundColor = .clear
    navigation.view.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(navigation.view)
    host.keyboardLayoutGuide.usesBottomSafeArea = false
    NSLayoutConstraint.activate([
      navigation.view.leadingAnchor.constraint(equalTo: host.leadingAnchor),
      navigation.view.trailingAnchor.constraint(equalTo: host.trailingAnchor),
      navigation.view.topAnchor.constraint(equalTo: host.topAnchor),
      navigation.view.bottomAnchor.constraint(equalTo: host.keyboardLayoutGuide.topAnchor),
    ])
    navigation.didMove(toParent: parent)
  }

  func view() -> UIView { host }

  private func applyAppearance(_ dark: Bool) {
    let style: UIUserInterfaceStyle = dark ? .dark : .light
    host.overrideUserInterfaceStyle = style
    navigation.overrideUserInterfaceStyle = style
    search.overrideUserInterfaceStyle = style
    search.searchBar.overrideUserInterfaceStyle = style
  }

  func willPresentSearchController(_ searchController: UISearchController) {
    channel.invokeMethod("active", arguments: true)
  }

  func didDismissSearchController(_ searchController: UISearchController) {
    channel.invokeMethod("active", arguments: false)
  }

  func updateSearchResults(for searchController: UISearchController) {
    channel.invokeMethod("query", arguments: searchController.searchBar.text ?? "")
  }

  deinit {
    channel.setMethodCallHandler(nil)
    navigation.willMove(toParent: nil)
    navigation.view.removeFromSuperview()
    navigation.removeFromParent()
  }
}

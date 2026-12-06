import AVFoundation
import Flutter
import UIKit

final class AvatarVideoFactory: NSObject, @preconcurrency FlutterPlatformViewFactory {
  let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) { self.messenger = messenger }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    FlutterStandardMessageCodec.sharedInstance()
  }

  @MainActor func create(withFrame frame: CGRect, viewIdentifier id: Int64, arguments args: Any?) -> FlutterPlatformView {
    AvatarVideoView(frame: frame, id: id, url: (args as? [String: String])?["url"], messenger: messenger)
  }
}

private final class AvatarLayerView: UIView {
  override class var layerClass: AnyClass { AVPlayerLayer.self }
  var videoLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

// This renderer owns only the portrait. Never configure the shared AVAudioSession here.
@MainActor
private final class AvatarVideoView: NSObject, @preconcurrency FlutterPlatformView {
  private let surface: AvatarLayerView
  private let player = AVQueuePlayer()
  private var looper: AVPlayerLooper?
  private var loading: Task<Void, Never>?
  private let channel: FlutterMethodChannel
  private var observations: [NSKeyValueObservation] = []
  private var failed = false
  // Dart owns play intent; a load that finishes while hidden must stay paused.
  private var wantsPlay = false

  init(frame: CGRect, id: Int64, url: String?, messenger: FlutterBinaryMessenger) {
    surface = AvatarLayerView(frame: frame)
    channel = FlutterMethodChannel(name: "buzz/avatar-video/\(id)", binaryMessenger: messenger)
    super.init()
    surface.isOpaque = false
    surface.backgroundColor = .clear
    surface.videoLayer.videoGravity = .resizeAspect
    player.isMuted = true
    player.preventsDisplaySleepDuringVideoPlayback = false
    surface.videoLayer.player = player
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(FlutterMethodNotImplemented); return }
      switch call.method {
      case "state":
        result(self.state)
      case "setPlaying":
        guard let playing = call.arguments as? Bool else {
          result(FlutterError(code: "bad-args", message: "setPlaying expects a Bool", details: nil))
          return
        }
        self.wantsPlay = playing
        if self.looper != nil {
          if playing {
            // A layer that left the composition while paused can stay unready
            // until the next loop. Re-attaching makes it show the current frame.
            if !self.surface.videoLayer.isReadyForDisplay {
              self.surface.videoLayer.player = nil
              self.surface.videoLayer.player = self.player
            }
            self.player.play()
          } else {
            self.player.pause()
          }
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    observations.append(surface.videoLayer.observe(\.isReadyForDisplay, options: [.new]) { [weak self] _, _ in
      self?.notify()
    })
    guard let url, let assetURL = URL(string: url), assetURL.scheme == "https",
          assetURL.host == "dwwgwmfqqjotj.cloudfront.net" else { return }
    loading = Task { @MainActor [weak self] in
      do {
        #if compiler(>=6.4)
        if #available(iOS 27.0, *), let player = self?.player {
          await withCheckedContinuation { continuation in
            player.setDisconnectedFromSystemAudio(true) { continuation.resume() }
          }
        }
        #endif
        let asset = AVURLAsset(url: assetURL)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
          throw CocoaError(.fileReadCorruptFile)
        }
        let range = try await track.load(.timeRange)
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
          throw CocoaError(.fileReadCorruptFile)
        }
        try video.insertTimeRange(range, of: track, at: .zero)
        video.preferredTransform = try await track.load(.preferredTransform)
        guard !Task.isCancelled, let self else { return }
        let looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: composition))
        self.looper = looper
        observations.append(looper.observe(\.status, options: [.initial, .new]) { [weak self] _, _ in self?.notify() })
        if wantsPlay { player.play() }
      } catch {
        guard !Task.isCancelled, let self else { return }
        failed = true
        notify()
      }
    }
  }

  private var state: String {
    if failed || looper?.status == .failed || player.status == .failed { return "failed" }
    return surface.videoLayer.isReadyForDisplay ? "ready" : "loading"
  }

  nonisolated private func notify() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      channel.invokeMethod("state", arguments: state)
    }
  }

  func view() -> UIView { surface }

  deinit {
    loading?.cancel()
    channel.setMethodCallHandler(nil)
    player.pause()
  }
}

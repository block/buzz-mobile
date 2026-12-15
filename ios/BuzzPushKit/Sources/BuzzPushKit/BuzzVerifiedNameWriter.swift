import Foundation

/// The app's single writer of verified-name frames and their cleanup. One serial
/// queue orders every frame and sweep, so cleanup never runs during a write and
/// frames commit in the order the app sent them.
public final class BuzzVerifiedNameWriter: @unchecked Sendable {
  /// Every outcome except `committed` should reach the app as a failure, so it
  /// sends the frame again on its next change.
  public enum Outcome: Equatable, Sendable {
    case committed
    /// The frame names a sign-in, receipt or key that is no longer current.
    case notCurrent
    /// The frame failed validation. Its sign-in's stored labels were hidden.
    case rejected
    /// Storage failed, including a rejected frame whose labels couldn't be hidden.
    case failed
  }

  private let containerURL: URL
  private let loadPrivateKey: @Sendable (String) -> String?
  private let queue: DispatchQueue

  public convenience init(
    containerURL: URL, loadPrivateKey: @escaping @Sendable (String) -> String?
  ) {
    self.init(
      containerURL: containerURL, loadPrivateKey: loadPrivateKey,
      queue: DispatchQueue(label: "xyz.block.buzz.verified-name-writer", qos: .utility))
  }

  init(
    containerURL: URL, loadPrivateKey: @escaping @Sendable (String) -> String?,
    queue: DispatchQueue
  ) {
    self.containerURL = containerURL
    self.loadPrivateKey = loadPrivateKey
    self.queue = queue
  }

  /// Decodes, checks and commits one frame on the writer queue, off the caller's
  /// thread. `completion` runs on that queue.
  public func apply(
    _ arguments: [String: Any], completion: @escaping @Sendable (Outcome) -> Void
  ) {
    let frame = FrameArguments(value: arguments)
    let store = BuzzVerifiedNameSnapshotStore(containerURL: containerURL)
    let loadPrivateKey = self.loadPrivateKey
    queue.async {
      completion(Self.outcome { try store.apply(arguments: frame.value, loadPrivateKey: loadPrivateKey) })
    }
  }

  /// Removes files for sign-ins that ended, after any frame already queued. An
  /// incomplete pass resumes on the next call instead of retrying in a loop.
  public func sweep() {
    let containerURL = self.containerURL
    queue.async { _ = try? BuzzVerifiedNameRetention.sweep(containerURL: containerURL) }
  }

  static func outcome(_ apply: () throws -> Bool) -> Outcome {
    do {
      return try apply() ? .committed : .notCurrent
    } catch let failure as BuzzVerifiedNameSnapshotStore.Failure {
      switch failure {
      case .invalidFrame, .invalidObservation: return .rejected
      case .invalidFrameMaskNotPublished, .unreadableSnapshot: return .failed
      }
    } catch {
      return .failed
    }
  }
}

/// Method-channel arguments are immutable Foundation values once decoded, and
/// the writer only reads them.
private struct FrameArguments: @unchecked Sendable {
  let value: [String: Any]
}

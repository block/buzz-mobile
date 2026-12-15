import Darwin
import Foundation

/// Private disk/window slice. Only the optional writer may apply frames, in
/// serial order. No Runner handler, retention trigger or delivery reader here.
struct BuzzVerifiedNameSnapshotStore {
  enum Failure: Error, Equatable {
    case unreadableSnapshot
    case invalidObservation
    case invalidFrame
    case invalidFrameMaskNotPublished
  }

  // Private candidate limits. Keep rank records for the whole sign-in (across
  // signer changes); when full, decline unseen subjects instead of evicting.
  static let maximumOrderingRecords = 1_024
  static let maximumSnapshotBytes = 512 * 1_024
  let containerURL: URL

  /// Admit the route before validating the body. An invalid, attributable
  /// export can hide this scope's committed labels, but is still an error.
  /// Run on the same optional queue as publication, between sweeps.
  @discardableResult
  func apply(arguments: [String: Any], loadPrivateKey: (String) -> String?) throws -> Bool {
    guard let route = BuzzVerifiedNameExport.Route(arguments: arguments)
    else { throw Failure.invalidFrame }
    guard let scope = route.currentScope(containerURL: containerURL, loadPrivateKey: loadPrivateKey)
    else { return false }
    guard let frame = BuzzVerifiedNameExport(arguments: arguments), Self.hasValidTimes(frame)
    else {
      try maskRejectedFrame(for: scope, loadPrivateKey: loadPrivateKey)
      throw Failure.invalidFrame
    }
    return try commit(frame, scope: scope, loadPrivateKey: loadPrivateKey)
  }

  /// Apply a decoded export. The raw entry point is the one that handles
  /// rejected input; neither path acknowledges a failed publication.
  @discardableResult
  func apply(_ frame: BuzzVerifiedNameExport, loadPrivateKey: (String) -> String?) throws -> Bool {
    guard Self.hasValidTimes(frame) else { throw Failure.invalidObservation }
    guard let scope = frame.route.currentScope(
      containerURL: containerURL, loadPrivateKey: loadPrivateKey)
    else { return false }
    return try commit(frame, scope: scope, loadPrivateKey: loadPrivateKey)
  }

  private static func hasValidTimes(_ frame: BuzzVerifiedNameExport) -> Bool {
    frame.authorityConfirmedAtMilliseconds > 0 && frame.subjects.allSatisfy { subject in
      guard subject.confirmedAtMilliseconds > 0 else { return false }
      if case .head(_, let createdAt, _) = subject.evidence { return createdAt >= 0 }
      return true
    }
  }

  private func maskRejectedFrame(for scope: BuzzNotificationCacheScope,
    loadPrivateKey: (String) -> String?) throws
  {
    do {
      // A missing file or already-empty window needs no write. An unreadable
      // record must not be reset, since that could discard ordering history.
      guard let masked = try snapshot(for: scope)?.maskingDisplayWindow() else { return }
      guard try publish(masked, loadPrivateKey: loadPrivateKey)
      else { throw Failure.invalidFrameMaskNotPublished }
    } catch {
      // Keep errors in the rejected-frame class. A caller must not report that
      // the mask committed; the previous file may still be readable.
      throw Failure.invalidFrameMaskNotPublished
    }
  }

  private func commit(_ frame: BuzzVerifiedNameExport, scope: BuzzNotificationCacheScope,
    loadPrivateKey: (String) -> String?) throws -> Bool
  {
    // A corrupt/unavailable existing record is not a new sign-in. In particular,
    // rebuilding it as empty would silently drop durable withdrawal fences.
    let previous = try snapshot(for: scope)
    let next = BuzzVerifiedNameSnapshot(frame: frame, scope: scope, previous: previous,
      maximumOrderingRecords: Self.maximumOrderingRecords)
    guard next.isValid(for: scope, maximumOrderingRecords: Self.maximumOrderingRecords)
    else { throw Failure.invalidObservation }
    return try publish(next, loadPrivateKey: loadPrivateKey)
  }

  private func publish(_ snapshot: BuzzVerifiedNameSnapshot, loadPrivateKey: (String) -> String?)
    throws -> Bool
  {
    let publication = try BuzzVerifiedNamePublication(encoding: JSONEncoder().encode(snapshot),
      maximumBytes: Self.maximumSnapshotBytes, containerURL: containerURL, scope: snapshot.scope)
    return try publication.publish(loadPrivateKey: loadPrivateKey)
  }

  /// Synchronous disk primitive for the writer and host tests, not a delivery
  /// entry point. Merely loading a record confers neither freshness nor access.
  func snapshot(for scope: BuzzNotificationCacheScope) throws -> BuzzVerifiedNameSnapshot? {
    let url = BuzzVerifiedNamePublication.fileURL(containerURL: containerURL, scope: scope)
    let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else {
      if errno == ENOENT { return nil }
      throw Failure.unreadableSnapshot
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size > 0, info.st_size <= Self.maximumSnapshotBytes,
      let data = try? handle.read(upToCount: Self.maximumSnapshotBytes + 1),
      data.count == info.st_size,
      let snapshot = try? JSONDecoder().decode(BuzzVerifiedNameSnapshot.self, from: data),
      snapshot.isValid(for: scope, maximumOrderingRecords: Self.maximumOrderingRecords)
    else { throw Failure.unreadableSnapshot }
    return snapshot
  }
}

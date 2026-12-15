import Foundation

@testable import BuzzPushKit

/// One notification's verified-name read, answered from memory.
final class FakeVerifiedNameRead: BuzzVerifiedNameRead, @unchecked Sendable {
  private let lock = NSLock()
  private var name: String?
  private var cancelled = false
  private var takeCount = 0
  private var cancelCount = 0

  init(name: String?) {
    self.name = name
  }

  /// Simulates the read finishing, possibly after delivery.
  func finish(with name: String) {
    lock.lock()
    self.name = name
    lock.unlock()
  }

  var takes: Int {
    lock.lock()
    defer { lock.unlock() }
    return takeCount
  }

  var cancels: Int {
    lock.lock()
    defer { lock.unlock() }
    return cancelCount
  }

  func takeIfReady(at now: Date) -> String? {
    lock.lock()
    defer { lock.unlock() }
    takeCount += 1
    return cancelled ? nil : name
  }

  func cancel() {
    lock.lock()
    cancelled = true
    cancelCount += 1
    lock.unlock()
  }
}

/// Records every read it begins.
final class FakeVerifiedNames: BuzzVerifiedNameReading, @unchecked Sendable {
  private let lock = NSLock()
  private let makeRead: (BuzzNotificationCacheScope, String) -> FakeVerifiedNameRead?
  private var begun: [(scope: BuzzNotificationCacheScope, sender: String)] = []
  private var started: [FakeVerifiedNameRead] = []

  init(_ makeRead: @escaping (BuzzNotificationCacheScope, String) -> FakeVerifiedNameRead?) {
    self.makeRead = makeRead
  }

  /// Every read answers with `name`, or isn't ready when `name` is nil.
  convenience init(name: String?) {
    self.init { _, _ in FakeVerifiedNameRead(name: name) }
  }

  var begins: [(scope: BuzzNotificationCacheScope, sender: String)] {
    lock.lock()
    defer { lock.unlock() }
    return begun
  }

  var reads: [FakeVerifiedNameRead] {
    lock.lock()
    defer { lock.unlock() }
    return started
  }

  func begin(scope: BuzzNotificationCacheScope, senderPubkey: String)
    -> (any BuzzVerifiedNameRead)?
  {
    let read = makeRead(scope, senderPubkey)
    lock.lock()
    begun.append((scope: scope, sender: senderPubkey))
    if let read { started.append(read) }
    lock.unlock()
    return read
  }
}

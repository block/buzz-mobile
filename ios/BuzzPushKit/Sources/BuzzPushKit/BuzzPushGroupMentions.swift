import Foundation

/// Data that arrives once, and the one caller that wants it when it does.
final class PendingData: @unchecked Sendable {
  private let lock = NSLock()
  private var result: Data??
  private var waiter: ((Data?) -> Void)?

  func finish(_ data: Data?) {
    lock.lock()
    result = .some(data)
    let waiter = self.waiter
    self.waiter = nil
    lock.unlock()
    waiter?(data)
  }

  func whenFinished(_ body: @escaping (Data?) -> Void) {
    lock.lock()
    guard let result else {
      waiter = body
      lock.unlock()
      return
    }
    lock.unlock()
    body(result)
  }
}

/// Lets exactly one caller through.
final class Once: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed = false

  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if claimed { return false }
    claimed = true
    return true
  }
}

extension BuzzPushNotificationResolver {
  private static let mentionsLimit = 10

  /// The oldest a message that caused a push can be: the hour the relay keeps a wake
  /// deliverable, and the 15 minutes it lets a message's time lag.
  static let oldestWakeAge = 3_600 + 900

  /// The read for a lease that opted into group push: mentions of `reader` that tag it
  /// with `p` or a group it is in with `g` (NIP-LM, `buzz:mentions-groups`), alone in a
  /// request. The relay refuses it without `kinds`: they are those a lease wakes for, on all of
  /// which a `g` tag mentions a group. It looks back the hour the relay keeps a wake deliverable, so the message
  /// that caused this push is in it, and takes the policies' query limit.
  static func mentionsFilter(reader: String, since now: Int) -> [String: Any] {
    [
      "kinds": [9, 40002, 45001, 45003],
      "#t": ["buzz:mentions", "buzz:mentions-groups"], "#p": [reader],
      "since": now - 3_600, "limit": mentionsLimit,
    ]
  }

  /// The signed request for that read, or nil when it can't be signed.
  static func mentionsRequest(
    url: URL, body: Data, privateKey: String, federatedIdentity: String?
  ) -> URLRequest? {
    guard
      let auth = try? NostrHTTPAuth.authorizationHeader(
        url: url, method: "POST", body: body, privateKeyHex: privateKey)
    else { return nil }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.httpBody = body
    request.timeoutInterval = 8
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue(auth, forHTTPHeaderField: "Authorization")
    request.setValue(federatedIdentity, forHTTPHeaderField: "Nostr-Federated-Identity")
    return request
  }

  /// The events that read returned. More than it asked for is not an answer to spend
  /// signature checks on.
  static func mentions(in data: Data?) -> [VerifiedNostrEvent] {
    guard let data, let events = try? JSONDecoder().decode([VerifiedNostrEvent].self, from: data),
      events.count <= mentionsLimit
    else { return [] }
    return events
  }
}

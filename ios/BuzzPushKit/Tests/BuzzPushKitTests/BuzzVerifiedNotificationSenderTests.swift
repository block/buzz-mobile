import Foundation
import XCTest

@testable import BuzzPushKit

final class BuzzVerifiedNotificationSenderTests: XCTestCase {
  private typealias Fixtures = BuzzPushNotificationResolverTests
  private typealias Relay = BuzzPushNotificationResolverTests.URLProtocolStub
  private static let assertion = "e30.eyJpYXQiOjAsImp0aSI6ImV4YW1wbGUifQ.c2ln"

  override func tearDown() {
    Relay.reset()
    super.tearDown()
  }

  func testColdDirectMessageUsesVerifiedNameWithoutKindZero() throws {
    let threadRoot = String(repeating: "a", count: 64)
    let room = Fixtures.channelID
    let message = try Fixtures.signedEvent(
      privateKey: Fixtures.profilePrivateKey, createdAt: Fixtures.now, kind: 9,
      tags: [["h", room], ["e", threadRoot, "", "root"]], content: "Hello from Alice")
    let name = try projection(sender: message.pubkey)
    let dm = try Fixtures.signedEvent(
      privateKey: Fixtures.relayPrivateKey, createdAt: Fixtures.now, kind: 39000,
      tags: [["d", room], ["t", "dm"]])
    let members = try Fixtures.signedEvent(
      privateKey: Fixtures.relayPrivateKey, createdAt: Fixtures.now, kind: 39002,
      tags: [["d", room], ["p", message.pubkey], ["p", Fixtures.ownPubkey]])
    Relay.handler = { request in
      if let issued = try Self.issueAssertion(request) { return issued }
      if request.httpMethod == "GET" {
        XCTAssertEqual(request.url?.absoluteString, "https://relay.example/")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/nostr+json")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Nostr-Federated-Identity"))
        return Fixtures.response(request, status: 200, data: try self.discovery(signer: dm.pubkey))
      }
      XCTAssertEqual(request.value(forHTTPHeaderField: "Nostr-Federated-Identity"), "Bearer \(Self.assertion)")
      let filters = try Self.filters(request)
      if filters.contains(where: { $0["kinds"] as? [Int] == [30382] }) {
        let filter = try XCTUnwrap(filters.first)
        XCTAssertEqual(filters.count, 1)
        XCTAssertEqual(filter["authors"] as? [String], [dm.pubkey])
        XCTAssertEqual(filter["#d"] as? [String], [message.pubkey])
        XCTAssertEqual(filter["limit"] as? Int, 1)
        XCTAssertTrue(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Nostr ") == true)
      }
      return try Self.events(request, filters: filters, records: [message, dm, members, name])
    }

    let result = try XCTUnwrap(resolve(makeResolver(authority: dm.pubkey)))
    XCTAssertEqual(result.title, "Alice Example")
    XCTAssertEqual(result.body, "Hello from Alice")
    XCTAssertEqual(result.senderPubkey, message.pubkey)
    XCTAssertNil(result.subtitle)
    XCTAssertNil(result.conversationDisplayName)
    XCTAssertEqual(result.conversationRecipientCount, 1)
    XCTAssertEqual(result.navigationTarget?.channelID, room)
    XCTAssertNotNil(result.replyContext)
    XCTAssertEqual(Relay.requests.filter { $0.url?.host == "identity.example" }.count, 1)
  }

  func testVerifiedNameTakesPrecedenceWithoutReplacingAvatarOrChannel() throws {
    let message = try signedMessage()
    let ordinary = try ordinaryProfile(picture: "https://images.example/avatar.png")
    let verified = try projection(sender: message.pubkey)
    let channel = try Fixtures.signedEvent(
      privateKey: Fixtures.relayPrivateKey, createdAt: Fixtures.now, kind: 39000,
      tags: [["d", Fixtures.channelID], ["t", "stream"], ["name", "General"]])
    let image = try XCTUnwrap(Data(base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aX1sAAAAASUVORK5CYII="))
    let info = try discovery(signer: verified.pubkey)
    Relay.handler = { request in
      if let issued = try Self.issueAssertion(request) { return issued }
      if request.httpMethod == "GET" {
        return Fixtures.response(request, status: 200,
          data: request.url?.host == "images.example" ? image : info)
      }
      return try Self.events(request, filters: Self.filters(request),
        records: [message, ordinary, verified, channel])
    }
    let result = try XCTUnwrap(resolve(makeResolver(authority: verified.pubkey, loadAvatar: true)))
    XCTAssertEqual(result.title, "Alice Example")
    XCTAssertEqual(result.subtitle, "#General")
    XCTAssertNotNil(result.senderAvatarPNG)
  }

  func testOnlyActiveValidHeadForExactSubjectCanOverrideOrdinaryName() throws {
    let message = try signedMessage()
    let ordinary = try ordinaryProfile()
    let active = try projection(sender: message.pubkey)
    let signer = active.pubkey
    let older = try projection(sender: message.pubkey, name: "Older Name", createdAt: Fixtures.now - 1)
    let sameSecond = try projection(sender: message.pubkey, name: "Other Name")
    let inactive = try projection(sender: message.pubkey, active: "false", createdAt: Fixtures.now + 1)
    let malformed = try projection(sender: message.pubkey, pTag: Fixtures.ownPubkey, createdAt: Fixtures.now + 1)
    let wrongSigner = try projection(sender: message.pubkey, privateKey: Fixtures.privateKey)
    let wrongSubject = try projection(sender: Fixtures.ownPubkey)
    let wrongP = try projection(sender: message.pubkey, pTag: Fixtures.ownPubkey)
    let badSignature = altered(active, sig: String(repeating: "0", count: 128))
    let badID = altered(active, id: String(repeating: "0", count: 64))
    let unboundedName = try projection(sender: message.pubkey, name: String(repeating: "a", count: 65))
    let invalidName = try projection(sender: message.pubkey, name: "Alice\u{202e} Example")
    let decomposed = try projection(sender: message.pubkey, name: "Jose\u{0301}")
    let validUnicode = try projection(sender: message.pubkey, name: "José Example")
    let cases: [(String, [VerifiedNostrEvent], String)] = [
      ("replacement", [older, active], "Alice Example"),
      ("tie ordered by lower ID", [sameSecond, active], active.id < sameSecond.id ? "Alice Example" : "Other Name"),
      ("inactive head", [inactive, active], "Ordinary Name"),
      ("malformed head", [active, malformed], "Ordinary Name"),
      ("wrong signer", [wrongSigner], "Ordinary Name"),
      ("wrong subject", [wrongSubject], "Ordinary Name"),
      ("wrong p tag", [wrongP], "Ordinary Name"),
      ("invalid signature", [badSignature], "Ordinary Name"),
      ("invalid event ID", [badID], "Ordinary Name"),
      ("oversized name", [unboundedName], "Ordinary Name"),
      ("format control", [invalidName], "Ordinary Name"),
      ("not NFC", [decomposed], "Ordinary Name"),
      ("valid Unicode", [validUnicode], "José Example"),
      ("no projection", [], "Ordinary Name"),
    ]
    let info = try discovery(signer: signer)
    for (label, projections, title) in cases {
      Relay.handler = { request in
        if let issued = try Self.issueAssertion(request) { return issued }
        if request.httpMethod == "GET" { return Fixtures.response(request, status: 200, data: info) }
        return try Self.events(request, filters: Self.filters(request),
          records: [message, ordinary] + projections)
      }
      let result = try XCTUnwrap(resolve(makeResolver()), label)
      XCTAssertEqual(result.title, title, label)
      XCTAssertEqual(result.body, message.content, label)
    }
  }

  func testFreshOrdinaryNameDoesNotRequireAnExtraRelayRoundTrip() throws {
    let first = try signedMessage()
    let second = try signedMessage(at: Fixtures.now + 1)
    let ordinary = try ordinaryProfile()
    let resolver = try makeResolver()
    func installRelay(message: VerifiedNostrEvent) {
      Relay.reset()
      Relay.handler = { request in
        if let issued = try Self.issueAssertion(request) { return issued }
        if request.httpMethod == "GET" {
          return Fixtures.response(request, status: 200, data: Data("{}".utf8))
        }
        return try Self.events(request, filters: Self.filters(request), records: [message, ordinary])
      }
    }
    installRelay(message: first)
    XCTAssertEqual(resolve(resolver)?.title, "Ordinary Name")
    XCTAssertTrue(Relay.requests.contains { $0.httpMethod == "GET" })
    installRelay(message: second)
    let result = resolve(resolver)
    XCTAssertEqual(result?.title, "Ordinary Name")
    XCTAssertEqual(result?.body, second.content)
    XCTAssertEqual(Relay.requests.count, 1)
  }

  func testNextNotificationDoesNotReuseNameAfterDisableFailureOrSignerChange() throws {
    let sender = try Fixtures.pubkey(for: Fixtures.profilePrivateKey)
    let verified = try projection(sender: sender)
    let info = try discovery(signer: verified.pubkey)
    let rotated = try discovery(signer: Fixtures.ownPubkey)
    let rotatedName = try projection(sender: sender, name: "Rotated Name", privateKey: Fixtures.privateKey)
    let resolver = try makeResolver(authority: verified.pubkey)
    let cases: [(String, Int, Data, [VerifiedNostrEvent], String, String?)] = [
      ("enabled", 200, info, [verified], "Alice Example", verified.pubkey),
      ("disabled", 200, Data("{}".utf8), [verified], "", nil),
      ("malformed discovery", 200,
        Data(#"{"federated_identity":{"public_profile":{"kind":"30382"}}}"#.utf8), [verified], "", nil),
      ("unreachable", 503, info, [verified], "", nil),
      ("new authority ignores old signer", 200, rotated, [verified], "", Fixtures.ownPubkey),
      ("new authority signs new name", 200, rotated, [verified, rotatedName], "Rotated Name", Fixtures.ownPubkey),
    ]
    for (i, row) in cases.enumerated() {
      let (label, status, document, projections, title, signer) = row
      let message = try signedMessage(at: Fixtures.now + i)
      Relay.reset()
      Relay.handler = { request in
        if let issued = try Self.issueAssertion(request) { return issued }
        if request.httpMethod == "GET" { return Fixtures.response(request, status: status, data: document) }
        let filters = try Self.filters(request)
        if filters.first?["kinds"] as? [Int] == [30382] {
          XCTAssertEqual(filters.first?["authors"] as? [String], signer.map { [$0] }, label)
        }
        return try Self.events(request, filters: filters, records: [message] + projections)
      }
      let result = try XCTUnwrap(resolve(resolver), label)
      XCTAssertEqual(result.title, title, label)
      XCTAssertEqual(result.body, message.content, label)
      XCTAssertEqual(Relay.requests.filter { $0.httpMethod == "GET" }.count, 1, label)
    }
  }

  func testVerifiedNameDiscoveryRefusesCrossOriginRedirect() throws {
    let message = try signedMessage()
    let ordinary = try ordinaryProfile()
    let verified = try projection(sender: message.pubkey)
    let info = try discovery(signer: verified.pubkey)
    Relay.redirect = { request in
      request.url?.host == "relay.example" && request.httpMethod == "GET"
        ? URL(string: "https://elsewhere.example/") : nil
    }
    Relay.handler = { request in
      if let issued = try Self.issueAssertion(request) { return issued }
      if request.httpMethod == "GET" { return Fixtures.response(request, status: 200, data: info) }
      return try Self.events(request, filters: Self.filters(request), records: [message, ordinary, verified])
    }
    XCTAssertEqual(resolve(try makeResolver())?.title, "Ordinary Name")
    XCTAssertFalse(Relay.requests.contains { $0.url?.host == "elsewhere.example" })
  }

  func testOrganizationSignOutDuringVerifiedProfileQuerySuppressesDelivery() throws {
    let message = try signedMessage()
    let verified = try projection(sender: message.pubkey)
    let info = try discovery(signer: verified.pubkey)
    let lock = NSLock()
    var signedIn = true
    let reachedNameQuery = expectation(description: "Queried the verified profile")
    Relay.handler = { request in
      if let issued = try Self.issueAssertion(request) { return issued }
      if request.httpMethod == "GET" { return Fixtures.response(request, status: 200, data: info) }
      let filters = try Self.filters(request)
      if filters.first?["kinds"] as? [Int] == [30382] {
        lock.lock()
        signedIn = false
        lock.unlock()
        reachedNameQuery.fulfill()
      }
      return try Self.events(request, filters: filters, records: [message, verified])
    }
    let resolver = try makeResolver { session in
      lock.lock()
      defer { lock.unlock() }
      return signedIn ? session : nil
    }
    XCTAssertNil(resolve(resolver))
    wait(for: [reachedNameQuery], timeout: 0.1)
    XCTAssertFalse(resolver.isStillAuthorized())
  }

  private func makeResolver(
    authority: String? = nil, loadAvatar: Bool = false,
    organizationSession: @escaping (BuzzOrganizationSession) -> BuzzOrganizationSession? = { $0 }
  ) throws -> BuzzPushNotificationResolver {
    let community = PushLeaseCommunity(
      id: "community-id", name: "Example", relayUrl: "wss://relay.example",
      relayMetadataPubkey: authority, pubkey: Fixtures.ownPubkey,
      policies: [PushResolutionPolicy(filter: PushLeaseFilter(kinds: [9], hTags: [Fixtures.channelID]))],
      notificationSessionID: "test-session")
    let snapshot = try JSONEncoder().encode(PushLeaseSnapshot(communities: [community]))
    let scope = try XCTUnwrap(BuzzNotificationCacheScope(community: community))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let cache = BuzzNotificationCache(directory: root, isCurrent: { $0 == scope })
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [Relay.self]
    let session = URLSession(configuration: configuration)
    let organization = BuzzOrganizationSession(
      origin: "https://identity.example", credential: "test-session", relayHosts: ["relay.example"])
    let issuer = BuzzRelayAssertionIssuer(
      session: session, loadSession: { organizationSession(organization) })
    let avatarLoader = loadAvatar ? BuzzNotificationAvatarLoader(
      directory: root, privateKey: { _ in Fixtures.privateKey }, isCurrent: { $0 == scope }) : nil
    avatarLoader?.startDownload = { request, _, bytes, completion in
      BuzzNotificationDownload.start(request: request, configuration: configuration,
        maximumBytes: bytes, completion: completion)
    }
    return BuzzPushNotificationResolver(
      session: session, loadCommunitiesData: { snapshot },
      loadPrivateKey: { _ in Fixtures.privateKey }, notificationCache: cache,
      avatarLoader: avatarLoader, assertionIssuer: issuer)
  }

  private static func issueAssertion(_ request: URLRequest) throws -> (HTTPURLResponse, Data)? {
    guard request.url?.host == "identity.example" else { return nil }
    return Fixtures.response(request, status: 200, data: try JSONSerialization.data(withJSONObject: [
      "assertion": assertion, "nostr_pubkey": Fixtures.ownPubkey, "expires_at": Fixtures.now + 300,
    ]))
  }

  private func resolve(_ resolver: BuzzPushNotificationResolver) -> BuzzPushResolution? {
    let completed = expectation(description: "Resolved notification")
    var result: BuzzPushResolution?
    resolver.resolve {
      result = $0
      completed.fulfill()
    }
    wait(for: [completed], timeout: 3)
    return result
  }

  private func signedMessage(at: Int = Fixtures.now) throws -> VerifiedNostrEvent {
    try Fixtures.signedEvent(
      privateKey: Fixtures.profilePrivateKey, createdAt: at, kind: 9,
      tags: [["h", Fixtures.channelID]], content: "Test message \(at)")
  }

  private func ordinaryProfile(picture: String? = nil) throws -> VerifiedNostrEvent {
    var profile = ["name": "Ordinary Name"]
    profile["picture"] = picture
    return try Fixtures.signedEvent(
      privateKey: Fixtures.profilePrivateKey, createdAt: Fixtures.now, kind: 0,
      content: String(decoding: JSONEncoder().encode(profile), as: UTF8.self))
  }

  private func projection(
    sender: String, name: String = "Alice Example", active: String = "true", pTag: String? = nil,
    privateKey: String = Fixtures.relayPrivateKey, createdAt: Int = Fixtures.now
  ) throws -> VerifiedNostrEvent {
    try Fixtures.signedEvent(
      privateKey: privateKey, createdAt: createdAt, kind: 30382,
      tags: [
        ["d", sender], ["p", pTag ?? sender], ["active", active], ["display_name", name],
        ["username", "alice"], ["issuer_label", "Example"], ["verified_at", "\(createdAt)"],
      ])
  }

  private func altered(_ event: VerifiedNostrEvent, id: String? = nil, sig: String? = nil) -> VerifiedNostrEvent {
    VerifiedNostrEvent(id: id ?? event.id, pubkey: event.pubkey, createdAt: event.createdAt,
      kind: event.kind, tags: event.tags, content: event.content, sig: sig ?? event.sig)
  }

  private func discovery(signer: String) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "self": signer,
      "federated_identity": ["public_profile": ["kind": 30382, "multiple_issuers": false]],
    ])
  }

  private static func filters(_ request: URLRequest) throws -> [[String: Any]] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: Fixtures.body(of: request)) as? [[String: Any]])
  }

  private static func events(
    _ request: URLRequest, filters: [[String: Any]], records: [VerifiedNostrEvent]
  ) throws -> (HTTPURLResponse, Data) {
    let kinds = filters.flatMap { $0["kinds"] as? [Int] ?? [] }
    return Fixtures.response(request, status: 200,
      data: try JSONEncoder().encode(records.filter { kinds.contains($0.kind) }))
  }
}

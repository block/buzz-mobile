import Foundation
import XCTest

@testable import BuzzPushKit

/// A lease that opted into group push is woken for mentions of a group the reader is in.
/// The extension finds them by reading mentions of the reader, and shows each as the relay
/// matched it: as if it tagged the reader with `p`.
extension BuzzPushNotificationResolverTests {
  private static let mutedChannelID = "223e4567-e89b-42d3-a456-426614174000"

  private func groupCommunity(
    groups: Bool, eligibility: Bool = true, id: String = "community-id"
  ) -> PushLeaseCommunity {
    let own = Self.ownPubkey
    var community = PushLeaseCommunity(
      id: id, name: "Community", relayUrl: "https://relay.example", pubkey: own,
      policies: [
        PushResolutionPolicy(
          filter: PushLeaseFilter(kinds: [9, 40002, 45001, 45003], pTags: [own]),
          ignore: [
            PushLeaseFilter(kinds: [9, 40002, 45001, 45003], authors: [own]),
            PushLeaseFilter(kinds: [9, 40002, 45001, 45003], hTags: [Self.mutedChannelID]),
          ],
          suppress: PushLeaseSuppression(pTagsMax: 20),
          groups: groups ? true : nil)
      ],
      notificationSessionID: "test-session")
    // Group push comes with preview eligibility.
    if groups && eligibility { community.groupsInstallationId = String(repeating: "a", count: 32) }
    return community
  }

  /// Answers the policies' query with `policies` and the mentions read with `mentions`,
  /// and records each mentions read. Preview eligibility returns the candidates in `queued`
  /// (all when nil), or fails with `eligibleStatus`.
  private func serve(
    policies: [VerifiedNostrEvent], queued: @escaping () -> Set<String>? = { nil },
    eligibleStatus: @escaping () -> Int = { 200 }, policiesStatus: @escaping () -> Int = { 200 },
    mentions: @escaping () -> (Int, [VerifiedNostrEvent])
  ) -> () -> [[[String: Any]]] {
    let lock = NSLock()
    var reads: [[[String: Any]]] = []
    URLProtocolStub.handler = { request in
      if request.url?.path == "/buzz/v1/push/eligible" {
        let body = try JSONSerialization.jsonObject(with: Self.body(of: request)) as? [String: Any]
        let ids = body?["event_ids"] as? [String] ?? []
        let allowed = queued()
        return Self.response(request, status: eligibleStatus(),
          data: try JSONEncoder().encode(["eligible_event_ids": ids.filter { allowed?.contains($0) ?? true }]))
      }
      let filters =
        try JSONSerialization.jsonObject(with: Self.body(of: request)) as? [[String: Any]] ?? []
      guard filters.contains(where: { $0["#t"] != nil }) else {
        return Self.response(
          request, status: policiesStatus(), data: try JSONEncoder().encode(policies))
      }
      lock.lock()
      reads.append(filters)
      lock.unlock()
      let (status, events) = mentions()
      return Self.response(request, status: status, data: try JSONEncoder().encode(events))
    }
    return {
      lock.lock()
      defer { lock.unlock() }
      return reads
    }
  }

  private func pushes(
    _ communities: PushLeaseCommunity..., groupMentionsBudget: TimeInterval = 4
  ) throws -> () -> String? {
    let snapshot = try snapshotData(communities)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: TimeInterval(Self.now))
    let cache = BuzzNotificationCache(directory: root, now: { now }, isCurrent: { _ in true })
    return {
      let resolver = self.makeResolver(
        communitiesData: snapshot,
        privateKeys: Dictionary(uniqueKeysWithValues: communities.map { ($0.id, Self.privateKey) }),
        cacheOverride: cache, now: now)
      resolver.groupMentionsBudget = groupMentionsBudget
      return self.resolve(resolver)?.body
    }
  }

  private func message(
    _ content: String, secondsAgo: Int, channel: String = channelID, tags: [[String]],
    author: String = profilePrivateKey
  ) throws -> VerifiedNostrEvent {
    try Self.signedEvent(
      privateKey: author, createdAt: Self.now - secondsAgo, kind: 9,
      tags: [["h", channel]] + tags, content: content)
  }

  func testGroupMentionAlertsOnceBesideAMentionByName() throws {
    let mention = try message("You", secondsAgo: 20, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    // My own group mention from another device never shows.
    let own = try message("From my laptop", secondsAgo: 5, tags: [["g", "team"]],
      author: Self.privateKey)
    let reads = serve(policies: [mention]) { (200, [own, group, mention]) }
    let push = try pushes(groupCommunity(groups: true))

    // The mention by name never waits for the group's, which the next push shows.
    XCTAssertEqual(push(), "You")
    XCTAssertEqual(push(), "The team")
    XCTAssertNil(push(), "neither is shown twice")
    XCTAssertEqual(reads().count, 3, "every push reads mentions")
    let read = try XCTUnwrap(reads().first)
    XCTAssertEqual(read.count, 1, "the mentions read is alone in its request")
    XCTAssertEqual(
      NSDictionary(dictionary: read[0]),
      NSDictionary(dictionary: [
        "kinds": [9, 40002, 45001, 45003],
        "#t": ["buzz:mentions", "buzz:mentions-groups"], "#p": [Self.ownPubkey],
        "since": Self.now - 3_600, "limit": 10,
      ]))
  }

  func testGroupMentionInAMutedConversationIsNotShown() throws {
    let muted = try message("Muted team", secondsAgo: 5, channel: Self.mutedChannelID,
      tags: [["g", "team"]])
    _ = serve(policies: []) { (200, [muted]) }
    XCTAssertNil(try pushes(groupCommunity(groups: true))())
  }

  func testOnlyMentionsTheRelayWokeThisPhoneForAreShown() throws {
    let queued = try message("Queued", secondsAgo: 20, tags: [["g", "team"]])
    // Named beside a group, the union passes the hellthread limit: no wake was queued.
    let crowd = (0..<19).map { ["p", String(format: "%064x", $0)] }
    let overCap = try message("Everyone", secondsAgo: 10, tags: crowd + [["g", "team"]])
    var allowed: Set<String> = [queued.id]
    _ = serve(policies: [], queued: { allowed }) { (200, [overCap, queued]) }
    let push = try pushes(groupCommunity(groups: true))

    XCTAssertEqual(push(), "Queued")
    XCTAssertNil(push())
    allowed.insert(overCap.id)
    XCTAssertEqual(push(), "Everyone", "an unqueued candidate stays unclaimed")
  }

  func testOrdinaryAlertsOnAnOptedInLeaseAreAsOnMain() throws {
    let mention = try message("You", secondsAgo: 20, tags: [["p", Self.ownPubkey]])
    // Twenty named besides the reader: over the hellthread limit, which still counts for a
    // message the policies' query found.
    let crowd = (0..<20).map { ["p", String(format: "%064x", $0)] }
    let crowded = try message("Crowded", secondsAgo: 10, tags: crowd + [["p", Self.ownPubkey]])
    let lock = NSLock()
    var asked = 0
    // The relay would refuse them all, but ordinary alerts never ask it.
    _ = serve(
      policies: [crowded, mention],
      queued: {
        lock.lock()
        asked += 1
        lock.unlock()
        return []
      }
    ) { (200, [crowded, mention]) }
    let push = try pushes(groupCommunity(groups: true))

    XCTAssertEqual(push(), "You")
    XCTAssertNil(push())
    lock.lock()
    defer { lock.unlock() }
    XCTAssertEqual(asked, 0)
  }

  func testFailedEligibilityDropsOnlyTheGroupMentions() throws {
    let mention = try message("You", secondsAgo: 20, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    var status = 503
    _ = serve(policies: [mention], eligibleStatus: { status }) { (200, [group, mention]) }
    let push = try pushes(groupCommunity(groups: true))

    XCTAssertEqual(push(), "You")
    XCTAssertNil(push())
    status = 200
    XCTAssertEqual(push(), "The team")
  }

  func testAHungMentionsReadNeverHoldsUpOtherMessages() throws {
    try assertHangingNeverHoldsUpOtherMessages { request in
      request.url?.path == "/query"
        && String(decoding: Self.body(of: request), as: UTF8.self).contains("buzz:mentions")
    }
  }

  func testAHungEligibilityCheckNeverHoldsUpOtherMessages() throws {
    try assertHangingNeverHoldsUpOtherMessages { $0.url?.path == "/buzz/v1/push/eligible" }
  }

  /// Requests that `hangs` picks never finish until the end. The other alert shows
  /// meanwhile, and the group mention once they answer.
  private func assertHangingNeverHoldsUpOtherMessages(
    _ hangs: @escaping (URLRequest) -> Bool
  ) throws {
    let mention = try message("You", secondsAgo: 20, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    _ = serve(policies: [mention]) { (200, [group, mention]) }
    let lock = NSLock()
    var hanging = true
    URLProtocolStub.finishLoading = { request in
      lock.lock()
      defer { lock.unlock() }
      return !(hanging && hangs(request))
    }
    // Far longer than the test waits, so only not waiting passes.
    let push = try pushes(groupCommunity(groups: true), groupMentionsBudget: 60)
    XCTAssertEqual(push(), "You")

    // With nothing else to show, a push waits for the group mention, but not for long.
    let short = try pushes(groupCommunity(groups: true), groupMentionsBudget: 0.25)
    XCTAssertEqual(short(), "You")
    XCTAssertNil(short())
    lock.lock()
    hanging = false
    lock.unlock()
    XCTAssertEqual(short(), "The team", "it stayed unclaimed")
  }

  func testAShownGroupMentionNeverMakesAnotherMessageTooOld() throws {
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    let mention = try message("You", secondsAgo: 1_000, tags: [["p", Self.ownPubkey]])
    _ = serve(policies: []) { (200, [group]) }
    let push = try pushes(groupCommunity(groups: true))
    XCTAssertEqual(push(), "The team")

    // Its community couldn't be read until now. Without the group mention it would show.
    _ = serve(policies: [mention]) { (200, [group]) }
    XCTAssertEqual(push(), "You")
    XCTAssertNil(push(), "neither is shown twice")
  }

  func testAGroupMentionShowsBeforeADirectOneTooOldToHaveCausedThePush() throws {
    let old = try message("Days ago", secondsAgo: 3 * 86_400, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    _ = serve(policies: [old]) { (200, [group]) }
    // Nothing was ever shown, so no watermark says how old a message may be.
    let push = try pushes(groupCommunity(groups: true))
    XCTAssertEqual(push(), "The team")
    XCTAssertNil(push())
    // Nor does it come from another community, whose lease didn't opt in.
    let both = try pushes(groupCommunity(groups: false, id: "other-id"), groupCommunity(groups: true))
    XCTAssertEqual(both(), "The team")
    XCTAssertNil(both())
    // With no lease that opted in, it shows, as it always has.
    XCTAssertEqual(try pushes(groupCommunity(groups: false))(), "Days ago")
  }

  func testAFailedPoliciesQueryLeavesTheGroupMentions() throws {
    let mention = try message("You", secondsAgo: 5, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    var status = 500
    _ = serve(policies: [mention], policiesStatus: { status }) { (200, [mention, group]) }
    let push = try pushes(groupCommunity(groups: true))
    // The read returned the mention by name too, which stays the query's to find.
    XCTAssertEqual(push(), "The team")
    status = 200
    XCTAssertEqual(push(), "You")
  }

  /// The relay counts the members of a tagged group, so a direct mention that also tags a
  /// large one causes no push. A push for something else still finds it, as on Android.
  func testADirectMentionWithALargeGroupShowsOnAnotherPush() throws {
    let mixed = try message(
      "You and everyone", secondsAgo: 20, tags: [["p", Self.ownPubkey], ["g", "everyone"]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    _ = serve(policies: [mixed], queued: { [group.id] }) { (200, [group, mixed]) }
    let push = try pushes(groupCommunity(groups: true))
    XCTAssertEqual(push(), "You and everyone")
    XCTAssertEqual(push(), "The team")
  }

  func testLeaseThatDidNotOptInMakesNoMentionsRead() throws {
    let mention = try message("You", secondsAgo: 20, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    let reads = serve(policies: [mention]) { (200, [group]) }
    let push = try pushes(groupCommunity(groups: false))

    XCTAssertEqual(push(), "You")
    XCTAssertNil(push())
    XCTAssertTrue(reads().isEmpty)
    // Nor does one that opted into groups without preview eligibility.
    _ = try pushes(groupCommunity(groups: true, eligibility: false))()
    XCTAssertTrue(reads().isEmpty)
  }

  func testFailedMentionsReadResolvesAsWithoutIt() throws {
    let mention = try message("You", secondsAgo: 20, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    var status = 400
    _ = serve(policies: [mention]) { (status, [group]) }
    let push = try pushes(groupCommunity(groups: true))

    XCTAssertEqual(push(), "You")
    XCTAssertNil(push())
    // Nothing was claimed for it, so a later push shows it.
    status = 200
    XCTAssertEqual(push(), "The team")
  }

  func testAnOversizedMentionsReadCostsOnlyTheGroupMentions() throws {
    let filler = try message(
      String(repeating: "x", count: BuzzPushNotificationResolver.maximumPresentationResponseBytes),
      secondsAgo: 30, tags: [["g", "team"]])
    try assertUnusableMentionsReadCostsOnlyTheGroupMentions([filler])
  }

  func testAMentionsReadWithMoreEventsThanAskedCostsOnlyTheGroupMentions() throws {
    try assertUnusableMentionsReadCostsOnlyTheGroupMentions(
      (0..<10).map { try message("Old \($0)", secondsAgo: 30 + $0, tags: [["g", "team"]]) })
  }

  /// `extra` makes the mentions read unusable until the relay stops sending it.
  private func assertUnusableMentionsReadCostsOnlyTheGroupMentions(
    _ extra: [VerifiedNostrEvent]
  ) throws {
    let mention = try message("You", secondsAgo: 20, tags: [["p", Self.ownPubkey]])
    let group = try message("The team", secondsAgo: 10, tags: [["g", "team"]])
    var events = [group] + extra
    _ = serve(policies: [mention]) { (200, events) }
    let push = try pushes(groupCommunity(groups: true))

    XCTAssertEqual(push(), "You")
    XCTAssertNil(push())
    // Nothing was claimed for it, so a later push shows it.
    events = [group]
    XCTAssertEqual(push(), "The team")
  }
}

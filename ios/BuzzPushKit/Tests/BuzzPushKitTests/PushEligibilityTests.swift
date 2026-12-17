import Foundation
import XCTest
@testable import BuzzPushKit

extension BuzzPushNotificationResolverTests {
  func testOnlyEligibleMessageCanBeClaimedAcrossWakes() throws {
    var account = community()
    account.eligibilityInstallationId = String(repeating: "a", count: 32)
    let snapshot = try snapshotData([account])
    let older = try Self.signedEvent(privateKey: Self.profilePrivateKey, createdAt: Self.now - 2,
      kind: 9, tags: [["h", Self.channelID]], content: "Allowed")
    let newer = try Self.signedEvent(privateKey: Self.profilePrivateKey, createdAt: Self.now - 1,
      kind: 9, tags: [["h", Self.channelID]], content: "Muted")
    var ids = [older.id]
    var status = 200
    URLProtocolStub.handler = { request in
      if request.url?.path == "/buzz/v1/push/eligible" {
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNotNil(request.value(forHTTPHeaderField: "Authorization"))
        return Self.response(request, status: status,
          data: try JSONEncoder().encode(["eligible_event_ids": ids]))
      }
      return Self.response(request, status: 200, data: try JSONEncoder().encode([newer, older]))
    }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let now = Date(timeIntervalSince1970: TimeInterval(Self.now))
    func wake() -> String? {
      resolve(makeResolver(communitiesData: snapshot, cacheOverride:
        BuzzNotificationCache(directory: root, now: { now }, isCurrent: { _ in true }),
        now: now))?.body
    }
    XCTAssertEqual(wake(), "Allowed")
    ids = []
    XCTAssertNil(wake())
    ids = [newer.id, newer.id]
    XCTAssertNil(wake())
    ids = [newer.id]
    status = 503
    XCTAssertNil(wake())
    status = 200
    XCTAssertEqual(wake(), "Muted")
    XCTAssertNil(wake())
  }
}

import Foundation

/// The notification extension's read-only view of a relay's NIP-FI verified profiles.
enum BuzzVerifiedNotificationSender {
  static let kind = 30382

  private struct RelayInfo: Decodable {
    struct FederatedIdentity: Decodable {
      struct Projection: Decodable {
        let kind: Int
        let multipleIssuers: Bool

        enum CodingKeys: String, CodingKey {
          case kind
          case multipleIssuers = "multiple_issuers"
        }
      }
      let publicProfile: Projection?

      enum CodingKeys: String, CodingKey {
        case publicProfile = "public_profile"
      }
    }
    let signer: String?
    let federatedIdentity: FederatedIdentity?

    enum CodingKeys: String, CodingKey {
      case signer = "self"
      case federatedIdentity = "federated_identity"
    }
  }

  static func authority(in document: Data) -> String? {
    guard let info = try? JSONDecoder().decode(RelayInfo.self, from: document),
      info.federatedIdentity?.publicProfile?.kind == kind,
      let key = info.signer, isExactPubkey(key)
    else { return nil }
    return key
  }

  static func isExactPubkey(_ value: String) -> Bool {
    isLowerHex(value, length: 64)
  }

  static func displayName(
    in events: [VerifiedNostrEvent], authority: String, sender: String
  ) -> String? {
    // Establish the head before parsing its fields. A signed retraction or a
    // malformed replacement at this address must not reveal an older name.
    let head = events.filter { event in
      guard event.kind == kind, event.pubkey == authority,
        let address = event.tags.first(where: { $0.first == "d" }),
        address.count > 1, address[1] == sender,
        isLowerHex(event.id, length: 64), isLowerHex(event.sig, length: 128)
      else { return false }
      return event.hasValidIDAndSignature()
    }.min {
      $0.createdAt == $1.createdAt ? $0.id < $1.id : $0.createdAt > $1.createdAt
    }
    guard let head, head.content.isEmpty, [7, 8].contains(head.tags.count) else { return nil }
    let required: Set<String> = [
      "d", "p", "active", "display_name", "username", "issuer_label", "verified_at",
    ]
    var tags: [String: String] = [:]
    for tag in head.tags {
      guard tag.count == 2, required.contains(tag[0]) || tag[0] == "full_name",
        tags.updateValue(tag[1], forKey: tag[0]) == nil
      else { return nil }
    }
    guard tags["d"] == sender, tags["p"] == sender, tags["active"] == "true",
      let name = tags["display_name"], isValidName(name),
      let username = tags["username"], isValidUsername(username),
      let issuer = tags["issuer_label"], isValidName(issuer),
      tags["full_name"].map(isValidName) ?? true,
      let rawTime = tags["verified_at"], rawTime.utf8.allSatisfy({ (48...57).contains($0) }),
      let time = Int(rawTime), time <= head.createdAt
    else { return nil }
    return name
  }

  private static func isLowerHex(_ value: String, length: Int) -> Bool {
    value.utf8.count == length
      && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private static func isValidUsername(_ value: String) -> Bool {
    (1...64).contains(value.utf8.count) && value.utf8.allSatisfy {
      (48...57).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
    }
  }

  private static func isValidName(_ value: String) -> Bool {
    let scalars = value.unicodeScalars
    guard (1...64).contains(scalars.count),
      scalars.first?.properties.isWhitespace == false,
      scalars.last?.properties.isWhitespace == false,
      value.utf8.elementsEqual(value.precomposedStringWithCanonicalMapping.utf8)
    else { return false }
    return !scalars.contains { scalar in
      switch scalar.properties.generalCategory {
      case .control, .format, .surrogate, .privateUse, .unassigned,
        .lineSeparator, .paragraphSeparator: true
      default: false
      }
    }
  }
}

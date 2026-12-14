import Foundation

/// One notification's presentation deadline, independent of the lifetime of its fetches.
final class BuzzNotificationEnrichmentOperation {
  enum RefreshResult {
    case profile(VerifiedNostrEvent?)
    case channel(VerifiedNostrEvent?, VerifiedNostrEvent?)
  }
  typealias Refresh = (Bool, Bool, @escaping (RefreshResult) -> Void) -> Void
  private let event: VerifiedNostrEvent
  private let community: PushLeaseCommunity
  private let scope: BuzzNotificationCacheScope
  private let cache: BuzzNotificationCache
  typealias LoadAvatar = (
    String, BuzzNotificationCacheScope, @escaping (Result<Data, Error>) -> Void
  ) -> Void
  typealias LoadVerifiedName = (@escaping (String?) -> Void) -> Void
  typealias ScheduleDeadline = (DispatchQueue, @escaping () -> Void) -> Void
  static let deliveryBudget: TimeInterval = 1.5
  private let loadAvatar: LoadAvatar?
  private let loadVerifiedName: LoadVerifiedName?
  private let scheduleDeadline: ScheduleDeadline
  private let now: () -> Date
  private let isCurrent: () -> Bool
  private let refresh: Refresh
  private var completion: ((BuzzPushResolution?) -> Void)?
  private let queue = DispatchQueue(label: "buzz.notification.enrichment")
  private let workQueue = DispatchQueue(
    label: "buzz.notification.enrichment.storage", qos: .utility)
  private var pendingProfile = false
  private var pendingChannel = false
  private var pendingVerifiedName = false
  private var hasFreshOrdinaryName = false
  private var verifiedName: String?
  private var avatarLoading = false
  private var profile: BuzzNotificationMetadata?
  private var ordinaryProfileMetadata: (displayName: String?, pictureHash: String?)?
  private var channel: BuzzNotificationMetadata?
  private var membership: BuzzNotificationMetadata?
  private var avatar: BuzzNotificationAvatar?

  init(
    event: VerifiedNostrEvent, community: PushLeaseCommunity, scope: BuzzNotificationCacheScope,
    cache: BuzzNotificationCache, avatarLoader: BuzzNotificationAvatarLoader?,
    now: @escaping () -> Date, isCurrent: @escaping () -> Bool,
    loadAvatar: LoadAvatar? = nil, loadVerifiedName: LoadVerifiedName? = nil,
    scheduleDeadline: @escaping ScheduleDeadline = { queue, action in
      queue.asyncAfter(deadline: .now() + deliveryBudget, execute: DispatchWorkItem(block: action))
    },
    refresh: @escaping Refresh, completion: @escaping (BuzzPushResolution?) -> Void
  ) {
    self.event = event
    self.community = community
    self.scope = scope
    self.cache = cache
    self.loadAvatar =
      loadAvatar
      ?? avatarLoader.map { loader in
        { source, scope, completion in
          loader.load(source: source, scope: scope, completion: completion)
        }
      }
    self.loadVerifiedName = loadVerifiedName
    self.scheduleDeadline = scheduleDeadline
    self.now = now
    self.isCurrent = isCurrent
    self.refresh = refresh
    self.completion = completion
  }

  func start() {
    queue.async { [self] in
      scheduleDeadline(queue) { [self] in deliver() }
      readCache { [self] in
        let refreshProfile = profile?.isFresh(at: now()) != true
        let refreshChannel =
          channelID != nil
          && (channel?.isFresh(at: now()) != true || membership?.isFresh(at: now()) != true)
        if loadVerifiedName != nil {
          hasFreshOrdinaryName = !refreshProfile && ordinaryProfileMetadata?.displayName != nil
          // A fully cached notification can already name its sender. Don't issue
          // a lookup whose result cannot improve that fast path in time.
          if !hasFreshOrdinaryName || (refreshChannel && community.relayMetadataPubkey != nil)
            || avatarSourceToRefresh != nil
          {
            fetchVerifiedName()
          }
        }
        if refreshProfile || refreshChannel {
          pendingProfile = refreshProfile
          pendingChannel = refreshChannel
          refresh(refreshProfile, refreshChannel) { [self] result in
            workQueue.async { [self] in
              if isCurrent() {
                do {
                  switch result {
                  case .profile(let profile):
                    if let profile { try cache.save(event: profile, scope: scope) }
                  case .channel(let channel, let membership):
                    try cache.saveChannel(channel: channel, membership: membership, scope: scope)
                  }
                } catch { report(error) }
              }
              readCache { [self] in
                switch result {
                case .profile: pendingProfile = false
                case .channel: pendingChannel = false
                }
                if !pendingProfile { fetchAvatar() }
              }
            }
          }
          if !pendingProfile { fetchAvatar() }
        } else {
          fetchAvatar()
        }
      }
    }
  }

  private var channelID: String? {
    BuzzPushNotificationResolver.tagValue("h", in: event)
  }

  private func readCache(completion: @escaping () -> Void) {
    workQueue.async { [self] in
      var loaded = BuzzNotificationCache.Presentation()
      do {
        loaded = try cache.presentation(
          scope: scope, sender: event.pubkey,
          channelID: channelID, authority: community.relayMetadataPubkey?.lowercased())
      } catch { report(error) }
      let snapshot = loaded
      let presentation = snapshot.profile.map {
        BuzzPushPresentationCacheStore.profileMetadata($0.event)
      }
      queue.async { [self] in
        profile = snapshot.profile
        ordinaryProfileMetadata = presentation
        avatar = snapshot.avatar
        channel = snapshot.channel
        membership = snapshot.membership
        completion()
      }
    }
  }

  private var avatarIsFresh: Bool {
    guard let avatar else { return false }
    let age = now().timeIntervalSince(avatar.savedAt)
    return age >= 0 && age < BuzzNotificationMetadata.freshness
  }

  private var avatarSourceToRefresh: String? {
    guard loadAvatar != nil, let profile,
      let source = BuzzNotificationCache.picture(profile.event),
      avatar?.source != source || !avatarIsFresh
    else { return nil }
    return source
  }

  private func fetchVerifiedName() {
    guard let loadVerifiedName, completion != nil else { return }
    pendingVerifiedName = true
    DispatchQueue.global(qos: .utility).async { [self] in
      loadVerifiedName { [self] name in
        queue.async { [self] in
          verifiedName = name
          pendingVerifiedName = false
          deliverIfReady()
        }
      }
    }
  }

  private func fetchAvatar() {
    guard !avatarLoading else { return }
    guard isCurrent(), let profile, let source = avatarSourceToRefresh, let loadAvatar
    else {
      deliverIfReady()
      return
    }
    avatarLoading = true
    // Decoding and persistence cannot occupy the delivery deadline's queue.
    workQueue.async { [self] in
      let requestID: String
      do {
        guard
          let registered = try cache.beginAvatarRequest(
            profileID: profile.event.id, pubkey: event.pubkey, scope: scope)
        else {
          readCache { [self] in
            avatarLoading = false
            deliverIfReady()
          }
          return
        }
        requestID = registered
      } catch {
        report(error)
        readCache { [self] in
          avatarLoading = false
          deliverIfReady()
        }
        return
      }
      loadAvatar(source, scope) { [self] result in
        workQueue.async { [self] in
          switch result {
          case .success(let data):
            do {
              try cache.saveAvatar(
                data, source: source, profileID: profile.event.id, requestID: requestID,
                pubkey: event.pubkey, scope: scope)
            } catch { report(error) }
          case .failure(let error): report(error)
          }
          readCache { [self] in
            avatarLoading = false
            deliverIfReady()
          }
        }
      }
    }
  }

  private func deliverIfReady() {
    if !pendingProfile && !pendingChannel && !avatarLoading
      && (!pendingVerifiedName || hasFreshOrdinaryName)
    {
      deliver()
    }
  }

  private func deliver() {
    guard let completion else { return }
    self.completion = nil
    guard isCurrent() else {
      completion(nil)
      return
    }
    let cachedProfile = profile.map { record in
      BuzzPushCachedProfile(
        communityID: community.id, relayOrigin: scope.relayOrigin,
        pubkey: event.pubkey, displayName: ordinaryProfileMetadata?.displayName,
        pictureHash: ordinaryProfileMetadata?.pictureHash, avatarPNG: avatar?.data,
        eventID: record.event.id, eventCreatedAt: record.event.createdAt,
        cachedAt: Int(record.checkedAt.timeIntervalSince1970))
    }
    let cachedChannel = community.relayMetadataPubkey.flatMap {
      BuzzPushNotificationResolver.ephemeralChannel(
        metadataEvent: channel?.event, membershipEvent: membership?.event, cached: nil,
        communityID: community.id, relayOrigin: scope.relayOrigin, relayMetadataPubkey: $0,
        cachedAt: Int(now().timeIntervalSince1970))
    }
    completion(
      BuzzPushNotificationResolver.makeResolution(
        event: event, community: community, profile: cachedProfile, channel: cachedChannel,
        verifiedName: verifiedName))
  }

  private func report(_ error: Error) {
    // These records are a rebuildable cache. Failure is observable, and the
    // next notification retries rather than treating it as an authoritative empty profile.
    NSLog("Notification enrichment failed: %@", String(describing: error))
  }
}

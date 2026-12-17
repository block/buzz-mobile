import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import 'channel_management_provider.dart';
import 'channels_provider.dart';

/// A channel's NIP-MA membership authority as one copy of its kind:39000
/// carried it, with that event's own `created_at` and id. A null authority
/// is a removal; a null revision is a copy restored from disk.
typedef MembershipAuthorityCopy = ({
  String? authority,
  ({int createdAt, String id})? revision,
});

/// The newest copy of a channel's membership authority seen so far, and
/// whether it came from the channel list (or a remembered link) rather than
/// a metadata read.
typedef ObservedMembershipAuthority = ({
  MembershipAuthorityCopy copy,
  bool listed,
});

/// Keeps the newest membership authority seen for one channel, so a later,
/// older copy (the list falling back to a directory entry, or dropping the
/// channel when membership ends) never brings back a manager the relay has
/// since replaced or removed.
@visibleForTesting
class MembershipAuthorityObserver
    extends ValueNotifier<ObservedMembershipAuthority?> {
  MembershipAuthorityObserver() : super(null);

  void observe(MembershipAuthorityCopy copy, {required bool listed}) {
    final best = value;
    if (best == null ||
        isNewerMetadataRevision(copy.revision, best.copy.revision) ||
        // Without revisions only the list moves forward, as it always has.
        (listed && copy.revision == null && best.copy.revision == null)) {
      value = (copy: copy, listed: listed);
    }
  }
}

/// Whether revision [a] is newer than [b]: the higher `created_at`, then the
/// lower id, as NIP-01 picks a replaceable event. Any revision is newer than
/// none.
bool isNewerMetadataRevision(
  ({int createdAt, String id})? a,
  ({int createdAt, String id})? b,
) =>
    a != null &&
    (b == null ||
        a.createdAt > b.createdAt ||
        (a.createdAt == b.createdAt && a.id.compareTo(b.id) < 0));

/// Watches [channelId]'s membership authority for as long as the calling
/// widget is mounted, for the same identity and relay.
///
/// It follows the channel list and, without starting or keeping alive any
/// read, the result of the conversation's own metadata read (if that read
/// exists). Both listeners belong to the provider container rather than the
/// widget, so they keep running while a covering route pauses the widget.
/// Listeners of the returned value are notified for every newer copy;
/// filter for the change you care about.
ValueListenable<ObservedMembershipAuthority?> useMembershipAuthorityObserver(
  BuildContext context,
  WidgetRef ref,
  String channelId, {
  required bool enabled,
}) {
  final pubkey = ref.watch(currentPubkeyProvider);
  final relay = ref.watch(
    relayConfigProvider.select((config) => config.baseUrl),
  );
  final observer = useMemoized(MembershipAuthorityObserver.new, [
    channelId,
    pubkey,
    relay,
  ]);
  useEffect(() => observer.dispose, [observer]);
  useEffect(() {
    if (!enabled) return null;
    final container = ProviderScope.containerOf(context, listen: false);
    final listed = container.listen(channelByIdProvider(channelId), (
      _,
      channel,
    ) {
      if (channel == null) return;
      observer.observe((
        authority: channel.membershipAuthority,
        revision: channel.metadataRevision,
      ), listed: true);
    }, fireImmediately: true);
    final details = channelDetailsProvider(channelId);
    // Weak: never flushes, mounts or counts as a listener, so an
    // invalidated read stays deferred until the conversation is back.
    final read = container.exists(details)
        ? container.listen(details, (_, next) {
            final answered = next.value;
            if (answered == null) return;
            observer.observe((
              authority: answered.membershipAuthority,
              revision: answered.metadataRevision,
            ), listed: false);
          }, weak: true)
        : null;
    return () {
      listed.close();
      read?.close();
    };
  }, [observer, enabled]);
  return observer;
}

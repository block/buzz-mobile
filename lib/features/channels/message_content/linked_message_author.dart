import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/deeplink/deep_link.dart';
import '../../../shared/relay/relay.dart';
import '../channel_identity_names_provider.dart';
import '../channels_provider.dart';
import 'link_normalizer.dart';

typedef LinkedMessageTarget = ({String channelId, String messageId});

/// Bare links and autolinks have identical labels and destinations after
/// normalization. Authored labels do not need a lookup.
final _canonical = RegExp(r'\[(buzz://message\?[^\s\]]+)\]\(\1\)');

Map<String, MessageDeepLink> canonicalMessageLinks(String normalized) {
  final links = <String, MessageDeepLink>{};
  if (!normalized.contains('buzz://message?')) return links;
  mapMarkdownProse(normalized, (prose) {
    for (final match in _canonical.allMatches(prose)) {
      final url = match[1]!;
      final uri = Uri.tryParse(url);
      if (uri == null) continue;
      if (parseBuzzDeepLink(uri) case final MessageDeepLink link) {
        links[url] = link;
      }
    }
    return prose;
  });
  return links;
}

final linkedMessageEventProvider = FutureProvider.autoDispose
    .family<NostrEvent?, LinkedMessageTarget>((ref, target) async {
      ref.watch(relayConfigProvider);
      if (ref.watch(relaySessionProvider.select((s) => s.status)) !=
          SessionStatus.connected) {
        return null;
      }
      final events = await ref
          .read(relaySessionProvider.notifier)
          .fetchHistory(
            NostrFilter(
              ids: [target.messageId],
              kinds: EventKind.channelMessageEventKinds,
              tags: {
                '#h': [target.channelId],
              },
              limit: 1,
            ),
          );
      return events
          .where(
            (e) =>
                e.id == target.messageId &&
                e.channelId == target.channelId &&
                EventKind.channelMessageEventKinds.contains(e.kind),
          )
          .firstOrNull;
    });

String linkedMessageLabel(
  WidgetRef ref,
  MessageDeepLink link,
  String? knownName,
) {
  final channel = ref.watch(
    channelsProvider.select((state) {
      final channel = state.asData?.value
          .where((c) => c.id == link.channelId)
          .firstOrNull;
      return channel == null
          ? null
          : (
              name: channel.name,
              withheld: channel.isPrivate && !channel.isMember,
              chat: channel.isSolo || channel.isDm,
            );
    }),
  );
  if (channel?.withheld == true) {
    return 'Private channel';
  }
  final name = channel?.name ?? knownName;
  if (name == null || name.isEmpty) return 'Message';
  if (channel?.chat == true) return name;
  final label = '#$name';
  if (channel == null) return label;
  final event = ref
      .watch(
        linkedMessageEventProvider((
          channelId: link.channelId,
          messageId: link.messageId,
        )),
      )
      .asData
      ?.value;
  if (event == null) return label;
  if (event.getTagValue('buzz:workflow') == 'true') return 'Workflow in $label';
  final key = event.pubkey.toLowerCase();
  final author = watchChannelIdentityLabels(
    ref,
    link.channelId,
    const [],
    linkedPubkeys: [key],
  )[key];
  return author == null ? label : '$author in $label';
}

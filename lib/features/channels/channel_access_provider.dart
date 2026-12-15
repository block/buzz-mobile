import 'package:hooks_riverpod/hooks_riverpod.dart';

/// Changes each time something confirms the reader may read a channel: the
/// relay says they were added, a refused chat reads again, or a Huddle admits
/// them to its backing channel. A live read the relay refused because the
/// reader is not a member waits for this instead of retrying.
///
/// Not auto-disposed: the typing state of a chat nobody shows still listens,
/// but Riverpod does not count an idle listener and would dispose it.
final channelAccessProvider =
    NotifierProvider.family<ChannelAccessNotifier, int, String>(
      ChannelAccessNotifier.new,
    );

class ChannelAccessNotifier extends Notifier<int> {
  ChannelAccessNotifier(this.channelId);

  final String channelId;

  @override
  int build() => 0;

  void confirm() => state++;
}

/// Confirms that the reader may read [channelId] now.
void confirmChannelAccess(Ref ref, String channelId) =>
    ref.read(channelAccessProvider(channelId).notifier).confirm();

import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/relay/relay.dart';
import '../../../shared/theme/theme_provider.dart';
import 'grouping.dart';

typedef Conversation = ({String channelId, bool solo});

final minimizedModeProvider = NotifierProvider.autoDispose
    .family<MinimizedPreference, MinimizedMode, Conversation>(
      MinimizedPreference.new,
    );

class MinimizedPreference extends Notifier<MinimizedMode> {
  MinimizedPreference(this.conversation);
  final Conversation conversation;
  String? _key;

  @override
  MinimizedMode build() {
    final me = ref.watch(myPubkeyProvider);
    final relay = ref.watch(
      relayConfigProvider.select((config) => config.baseUrl),
    );
    final key = _key = me == null
        ? null
        : 'minimized:$relay:$me:${conversation.channelId}';
    final saved = key == null ? null : ref.watch(savedPrefsProvider).get(key);
    return switch (saved) {
      'rows' => MinimizedMode.rows,
      'gutter' => MinimizedMode.gutter,
      _ => conversation.solo ? MinimizedMode.rows : MinimizedMode.gutter,
    };
  }

  Future<bool> save(MinimizedMode next) async {
    final key = _key;
    if (key == null) return false;
    if (state == next) return true;
    final prefs = ref.read(savedPrefsProvider);
    final previous = state;
    state = next;
    try {
      if (await prefs.setString(key, next.name)) return true;
    } catch (_) {
      // Restore the previous choice in the preferences memory cache too.
    }
    if (prefs.get(key) == next.name) {
      if (ref.mounted && key == _key) state = previous;
      try {
        await prefs.setString(key, previous.name);
      } catch (_) {
        // Report the original failure to the caller.
      }
    }
    return false;
  }
}

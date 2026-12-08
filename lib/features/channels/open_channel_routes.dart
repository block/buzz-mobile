import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// The page a route was opened for: a channel, and the thread or message it
/// was opened at.
typedef OpenedConversation = ({
  String channelId,
  String? threadRootId,
  String? messageId,
});

/// The routes currently showing each channel's page, newest last.
///
/// A share to a conversation that is already open goes to that page's
/// composer, so one composer owns the draft and its attachments. Opening a
/// conversation that is already open goes back to that page.
class OpenChannelRoutes {
  final _routes = <String, List<(Route<Object?>, OpenedConversation)>>{};

  /// The newest route showing [channelId] that is still on a navigator.
  Route<Object?>? latest(String channelId) {
    final routes = _routes[channelId];
    if (routes == null) return null;
    for (final (route, _) in routes.reversed) {
      if (route.isActive) return route;
    }
    return null;
  }

  /// The newest active route opened for exactly [target].
  Route<Object?>? latestFor(OpenedConversation target) {
    final routes = _routes[target.channelId];
    if (routes == null) return null;
    for (final (route, opened) in routes.reversed) {
      if (route.isActive && opened == target) return route;
    }
    return null;
  }

  VoidCallback _register(OpenedConversation opened, Route<Object?> route) {
    final routes = _routes.putIfAbsent(opened.channelId, () => []);
    final entry = (route, opened);
    routes.add(entry);
    return () {
      routes.remove(entry);
      if (routes.isEmpty) _routes.remove(opened.channelId);
    };
  }
}

/// Whether [route] is what [top] shows: current on its own navigator and on
/// every navigator hosting it, up to [top].
bool isOpenChannelShown(Route<Object?> route, NavigatorState top) {
  Route<Object?>? shown = route;
  while (shown != null && shown.isCurrent) {
    final navigator = shown.navigator;
    if (navigator == top) return true;
    if (navigator == null) return false;
    // A pane hidden behind expanded Home keeps its routes current.
    if (!ConversationPaneScope.readActive(navigator.context)) return false;
    shown = ModalRoute.of(navigator.context);
  }
  return false;
}

final openChannelRoutesProvider = Provider<OpenChannelRoutes>(
  (ref) => OpenChannelRoutes(),
);

/// Records that this page's route shows [channelId], at [threadRootId] or
/// [messageId] when it was opened there, while it is mounted.
void useOpenChannelRoute(
  WidgetRef ref,
  String channelId, {
  String? threadRootId,
  String? messageId,
}) {
  final route = ModalRoute.of(useContext());
  useEffect(() {
    if (route == null) return null;
    return ref.read(openChannelRoutesProvider)._register((
      channelId: channelId,
      threadRootId: threadRootId,
      messageId: messageId,
    ), route);
  }, [channelId, threadRootId, messageId, route]);
}

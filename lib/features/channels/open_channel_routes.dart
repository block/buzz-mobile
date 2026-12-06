import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// One request to place a message or open its thread on a mounted channel.
class ChannelMessageTarget {
  ChannelMessageTarget(this.messageId, this.threadRootId);

  final String messageId;
  final String? threadRootId;
}

class OpenChannelRoute {
  const OpenChannelRoute(this.route, this.messageTarget);

  final Route<Object?> route;
  final ValueNotifier<ChannelMessageTarget?> messageTarget;
}

/// The routes currently showing each channel's page, newest last.
///
/// A share to a conversation that is already open goes to that page's
/// composer, so one composer owns the draft and its attachments.
class OpenChannelRoutes {
  final _routes = <String, List<OpenChannelRoute>>{};

  /// The newest route showing [channelId] that is still on a navigator.
  OpenChannelRoute? latest(String channelId, {NavigatorState? shownOn}) {
    final routes = _routes[channelId];
    if (routes == null) return null;
    for (final open in routes.reversed) {
      if (open.route.isActive &&
          (shownOn == null || isOpenChannelShown(open.route, shownOn))) {
        return open;
      }
    }
    return null;
  }

  VoidCallback _register(String channelId, OpenChannelRoute open) {
    final routes = _routes.putIfAbsent(channelId, () => [])..add(open);
    return () {
      routes.remove(open);
      if (routes.isEmpty) _routes.remove(channelId);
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

/// Records that this page's route shows [channelId] while it is mounted.
ChannelMessageTarget? useOpenChannelRoute(WidgetRef ref, String channelId) {
  final route = ModalRoute.of(useContext());
  final messageTarget = useValueNotifier<ChannelMessageTarget?>(null, [
    channelId,
    route,
  ]);
  useEffect(() {
    if (route == null) return null;
    return ref
        .read(openChannelRoutesProvider)
        ._register(channelId, OpenChannelRoute(route, messageTarget));
  }, [channelId, route]);
  return useValueListenable(messageTarget);
}

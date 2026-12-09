import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'channel.dart';
import 'channel_detail_page.dart';
import 'open_channel_routes.dart';

/// What a tap on a message, notification or search result opens.
class ConversationTarget {
  const ConversationTarget({
    required this.channel,
    this.threadRootId,
    this.messageId,
    this.focusComposer = false,
    this.placement = ChannelRoutePlacement.lookup,
    this.personalChat = false,
    this.awaitsWindow = false,
  });

  final Channel channel;

  /// The thread's root, when the target is a reply in a thread.
  final String? threadRootId;

  /// The message to land on, in the thread or the channel.
  final String? messageId;
  final bool focusComposer;
  final ChannelRoutePlacement placement;
  final bool personalChat;

  /// Reads the target once the channel's newest window is current, as for a
  /// Search hit that window usually holds.
  final bool awaitsWindow;

  /// Whether this opens somewhere specific, not just the channel.
  bool get isAnchored => threadRootId != null || messageId != null;

  OpenedConversation get _opened =>
      (channelId: channel.id, threadRootId: threadRootId, messageId: messageId);

  Widget buildPage() => ChannelDetailPage(
    channel: channel,
    placement: placement,
    personalChat: personalChat,
    initialMessageId: messageId,
    initialThreadRootId: threadRootId,
    focusComposer: focusComposer,
    targetsAwaitWindow: awaitsWindow,
    // A thread is the page itself, so one Back leaves it, for members and
    // readers alike.
    initialThreadRouteBehavior: InitialThreadRouteBehavior.inPlace,
  );
}

/// Opens [target] as one page: its thread when it is a thread reply, else the
/// channel at its message.
///
/// A workspace with a detail pane shows it there, replacing what the pane
/// showed. Otherwise it is pushed, unless a page opened for the same target is
/// already what the person sees, which is kept. A page buried under others is
/// not popped back to: that could discard unsaved work above it.
///
/// [selectionId] names the pane selection; it defaults to the message, else the
/// channel. Pass [usePane] false, or [routeBuilder], for a route that belongs
/// on the navigator stack, such as Home's centered conversation. Pass
/// [replacing] from a stand-in for this conversation, such as its Unreads page,
/// so the conversation takes its place rather than returning to it. Pass
/// [navigator] to open on a navigator that outlives [context], which then only
/// needs to be above it.
Future<void> openConversation(
  BuildContext context,
  ConversationTarget target, {
  String? selectionId,
  bool usePane = true,
  bool replacing = false,
  NavigatorState? navigator,
  PageRoute<void> Function(WidgetBuilder builder)? routeBuilder,
}) async {
  final id = selectionId ?? target.messageId ?? target.channel.id;
  final pane = usePane && navigator == null
      ? ConversationPaneScope.maybeOf(context)
      : null;
  if (pane != null) {
    // The page for this target is already open, including one a quick second
    // tap reaches while the first is still landing: return to it. An anchored
    // target the selected page was not opened for reopens it there.
    final opened =
        !target.isAnchored ||
        ProviderScope.containerOf(
              context,
              listen: false,
            ).read(openChannelRoutesProvider).latestFor(target._opened) !=
            null;
    if (pane.selectedId == id && !replacing && opened) {
      returnToConversationPane(context);
    } else {
      pane.open(
        id,
        (_) => target.buildPage(),
        reopen: target.isAnchored || replacing,
      );
    }
    return;
  }
  final stack = navigator ?? Navigator.of(context);
  final open = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(openChannelRoutesProvider).latestFor(target._opened);
  if (open != null && isOpenChannelShown(open, stack)) return;
  Widget builder(BuildContext _) => target.buildPage();
  final route =
      routeBuilder?.call(builder) ??
      ConversationPageRoute<void>(builder: builder);
  if (replacing) {
    await stack.pushReplacement(route);
  } else {
    await stack.push(route);
  }
}

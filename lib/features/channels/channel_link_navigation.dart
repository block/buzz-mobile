import 'dart:async';

import 'package:buzz/shared/auth/auth.dart';
import 'package:buzz/shared/channels/open_channel_routes.dart';
import 'package:buzz/shared/deeplink/deep_link.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/widgets/buzz_loading_indicator.dart';
import 'package:buzz/shared/widgets/feedback_snackbar.dart';
import 'package:buzz/shared/widgets/adaptive_conversation_pane.dart';
import 'package:buzz/shared/widgets/native_profile_sheet.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import 'channel.dart';
import 'channels_provider.dart';
import 'open_conversation.dart';

// Decided: block for one bounded lookup, then open or show an error without queuing a retry.
const _lookupLimit = Duration(seconds: 5);

Future<void> openChannelLink({
  required BuildContext context,
  required WidgetRef ref,
  required String channelId,
  required String currentChannelId,
}) async {
  if (channelId == currentChannelId) return;
  await openConversationLink(
    context,
    ref,
    ChannelDeepLink(channelId: channelId),
  );
}

final conversationLinkOpenerProvider = Provider((ref) => openConversationLink);

Future<void> openConversationLink(
  BuildContext context,
  WidgetRef ref,
  BuzzDeepLink link,
) async {
  final id = switch (link) {
    ChannelDeepLink(:final channelId) ||
    MessageDeepLink(:final channelId) => channelId,
    _ => throw ArgumentError.value(link),
  };
  if (NativeProfileSheet.maybeOf(context) != null) {
    // The sheet's context and WidgetRef go away when UIKit restores the app.
    final restored = Navigator.of(
      context,
      rootNavigator: true,
    ).overlay!.context;
    final connection = ref.read(relayConfigProvider);
    await dismissNativeProfilesForNavigation();
    if (!restored.mounted) return;
    final container = ProviderScope.containerOf(restored, listen: false);
    if (!identical(container.read(relayConfigProvider), connection)) return;
    return _openLink(restored, id, link);
  }
  return _openLink(context, id, link);
}

Future<void> _openLink(
  BuildContext context,
  String id,
  BuzzDeepLink link,
) async {
  if (reuseShownChannel(context, id, link)) return;
  // Incoming messages can replace the tapped row while its page stays open.
  final navigator = Navigator.of(context);
  final channel = await resolveChannelToOpen(context, id);
  if (channel == null || !navigator.mounted) return;

  await openConversation(
    navigator.context,
    ConversationTarget(
      channel: channel,
      messageId: link is MessageDeepLink ? link.messageId : null,
      threadRootId: link is MessageDeepLink ? link.threadRootId : null,
    ),
    navigator: navigator,
    routeBuilder: (builder) => ConversationPageRoute<void>(builder: builder),
  );
}

bool reuseShownChannel(
  BuildContext context,
  String channelId,
  BuzzDeepLink link,
) {
  if (link is! ChannelDeepLink && link is! MessageDeepLink) return false;
  final open = ProviderScope.containerOf(context, listen: false)
      .read(openChannelRoutesProvider)
      .latest(channelId, shownOn: Navigator.of(context));
  if (open == null) return false;
  if (link is MessageDeepLink) {
    // An earlier target still being placed keeps this page; the new one
    // gets its own, as before reuse.
    if (open.pendingTarget?.placed == false) return false;
    open.messageTarget.value = ChannelMessageTarget(
      link.messageId,
      link.threadRootId,
    );
  }
  return true;
}

// Also covers search and two taps delivered before the barrier's first frame.
final _resolving = <NavigatorState, Completer<void>>{};

Future<void>? activeChannelLookup(BuildContext context) =>
    _resolving[Navigator.of(context, rootNavigator: true)]?.future;

Future<Channel?> resolveChannelToOpen(
  BuildContext context,
  String channelId, {
  // An incoming link is already consumed. Report an interrupted opening.
  bool Function()? canDispatch,
  // A share can still reach its composer when another page must stay up.
  void Function(Channel? channel, bool recording)? onShareWithoutNavigation,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final notifier = container.read(channelsProvider.notifier);
  // Search may have opened the share's composer before the list caught up.
  // The route alone is not scoped to the current relay and identity.
  if (onShareWithoutNavigation != null &&
      container.read(openChannelRoutesProvider).latest(channelId) != null) {
    final open = notifier.channelById(channelId);
    if (open != null) return open;
  }
  final listed = notifier.channelForLink(channelId);
  if (listed != null) return listed;

  final navigator = Navigator.of(context, rootNavigator: true);
  final canPresent = mayCoverConversation(
    context,
    navigator: navigator,
    // Shares report one outcome after checking the target.
    notify: onShareWithoutNavigation == null,
  );
  if (!canPresent && onShareWithoutNavigation == null) return null;
  final page = ModalRoute.of(context);
  final connection = container.read(relayConfigProvider);
  if (_resolving.containsKey(navigator)) return null;
  final finished = _resolving[navigator] = Completer<void>();
  final signer = container.read(myPubkeyProvider);
  final progress = _LookupProgress();
  if (canPresent) unawaited(navigator.push(progress));
  final listedTarget = Completer<Channel>();
  final interrupted = Completer<Channel?>();
  void stop() {
    if (!interrupted.isCompleted) {
      interrupted.complete(null);
    }
  }

  // A saved list or a live update can supply the target while HTTP is in flight.
  final list = container.listen(channelsProvider, (_, channels) {
    if (listedTarget.isCompleted || !channels.hasValue) return;
    final target = notifier.channelForLink(channelId);
    if (target != null) listedTarget.complete(target);
  });
  final config = container.listen(relayConfigProvider, (_, _) => stop());
  final identity = container.listen(myPubkeyProvider, (_, _) => stop());
  bool sameScope() =>
      !interrupted.isCompleted &&
      navigator.mounted &&
      identical(container.read(relayConfigProvider), connection) &&
      container.read(myPubkeyProvider) == signer;
  bool active() =>
      !finished.isCompleted &&
      (canDispatch?.call() ?? true) &&
      (progress.isCurrent || onShareWithoutNavigation != null) &&
      sameScope();

  final relay = container.read(relaySessionProvider.notifier);
  final deadline = relay.elapsed + _lookupLimit;
  Object? failure;
  Future<Channel?> lookup() async {
    // Restoring local sign-in rebuilds the session and retires its requests.
    if (connection.nsec != null && container.read(authProvider).isLoading) {
      await container.read(authProvider.future);
      if (!active()) return null;
    }
    // Give a local snapshot a turn to load. POST /query signs its own
    // request and can run before socket authentication or list delivery.
    if (container.read(channelsProvider).isLoading) {
      await Future<void>.value();
    }
    if (!active()) return null;
    final remaining = deadline - relay.elapsed;
    if (remaining <= Duration.zero) throw TimeoutException('Lookup expired');
    final saved = notifier.channelForLink(channelId);
    if (saved != null) return saved;
    try {
      return await notifier.fetchLinkedChannel(
        channelId,
        remaining,
        eligible: () => !listedTarget.isCompleted && active(),
      );
    } catch (_) {
      // A failed POST need not beat an initial list already on its way.
      // The outer timeout and scope listeners still bound this wait.
      if (!active()) rethrow;
      final loading = notifier.pendingChannelList;
      if (loading == null) rethrow;
      final rows = await loading;
      if (!active()) return null;
      final listed = rows.where((row) => row.id == channelId).firstOrNull;
      if (listed == null) rethrow;
      return listed;
    }
  }

  Channel? channel;
  bool current;
  try {
    channel = await Future.any([
      interrupted.future,
      listedTarget.future,
      lookup(),
    ]).timeout(_lookupLimit);
  } catch (error) {
    failure = error;
  } finally {
    current = progress.isCurrent;
    list.close();
    config.close();
    identity.close();
    if (progress.isActive) navigator.removeRoute(progress);
    _resolving.remove(navigator);
    finished.complete();
  }
  if (!navigator.mounted) return null;
  final available = sameScope() && (canDispatch?.call() ?? true);
  if (!available && onShareWithoutNavigation != null) return null;
  final canNavigate =
      available &&
      current &&
      progress.origin?.isCurrent == true &&
      (page?.navigator == navigator || page?.isCurrent != false);
  if (!canNavigate || channel == null) {
    if (onShareWithoutNavigation != null) {
      onShareWithoutNavigation(channel, !canPresent);
      return null;
    }
    if (!canNavigate && canDispatch == null) return null;
  } else {
    notifier.rememberLinkedChannel(channel);
    return channel;
  }
  ScaffoldMessenger.of(navigator.context).showFeedbackSnackBar(
    SnackBar(
      content: Text(
        !canNavigate || failure != null
            ? 'Could not open the conversation'
            : 'Conversation not found here',
      ),
    ),
    kind: ToastKind.error,
  );
  return null;
}

/// Notifications can arrive on top of a chat even though the dispatcher
/// lives on Home. Remember the route actually covered by this lookup.
class _LookupProgress extends RawDialogRoute<void> {
  _LookupProgress()
    : super(
        barrierDismissible: false,
        transitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => const PopScope(
          canPop: false,
          child: Center(
            child: BuzzLoadingIndicator(semanticLabel: 'Opening conversation'),
          ),
        ),
      );

  Route<dynamic>? origin;

  @override
  void didChangePrevious(Route<dynamic>? previousRoute) {
    origin ??= previousRoute;
    super.didChangePrevious(previousRoute);
  }
}

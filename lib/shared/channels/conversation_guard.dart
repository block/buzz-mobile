import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../community/community_provider.dart';
import '../relay/relay_provider.dart';
import '../theme/theme.dart';
import '../widgets/frosted_app_bar.dart';
import '../widgets/frosted_scaffold.dart';

/// The destination at navigation time, before the first frame of a route.
class ConversationCommunity {
  const ConversationCommunity._(this.config, this.name, this.communityId);

  // A lookup may cover several sheets that retire together. Distinguish
  // those removals from navigation by the user.
  static final _retired = Expando<bool>();
  static bool retired(Route<dynamic>? route) =>
      route != null && _retired[route] == true;

  final RelayConfig config;
  final String name;
  final String? communityId;

  String get notice => 'Switch back to $name to continue this conversation.';

  // An editor keeps its controller and pauses its contents itself.
  static const editSheet = RouteSettings(name: 'conversation-edit');

  /// Recheck at the point of use, even before a switch rebuilds the page.
  bool matches(ProviderContainer container) =>
      config.isSameCommunity(container.read(relayConfigProvider)) &&
      (communityId == null ||
          communityId == container.read(activeCommunityProvider).value?.id);

  bool active(WidgetRef ref) {
    if (!ref.watch(relayConfigProvider.select(config.isSameCommunity))) {
      return false;
    }
    if (communityId == null) return true;
    final id = ref.watch(
      activeCommunityProvider.select((state) => state.value?.id),
    );
    return id == communityId;
  }

  Widget get pausedEditor => SafeArea(
    child: Padding(
      padding: const EdgeInsets.all(Grid.md),
      child: Semantics(liveRegion: true, child: Text(notice)),
    ),
  );

  static ConversationCommunity capture(BuildContext context) {
    final container = ProviderScope.containerOf(context, listen: false);
    final config = container.read(relayConfigProvider);
    final active = container.exists(activeCommunityProvider)
        ? container.read(activeCommunityProvider).value
        : null;
    final label = active?.name.trim() ?? '';
    return ConversationCommunity._(
      config,
      label.isEmpty
          ? Uri.tryParse(config.baseUrl)?.host ?? config.baseUrl
          : label,
      active?.id,
    );
  }

  static ConversationCommunity? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_ConversationScope>()?.community;

  static ConversationCommunity resolve(BuildContext context) =>
      of(context) ?? capture(context);

  /// A transient route's actions close over the old page's widgets. Retire
  /// them on switch, even when a notification has pushed another route above.
  Widget transient(Widget child) =>
      ConversationGuard(community: this, transient: true, child: child);
}

/// Unmount the whole reader, including the composer and its subscriptions.
/// Remounting restores the original account's persistent draft.
class ConversationGuard extends HookConsumerWidget {
  const ConversationGuard({
    super.key,
    this.community,
    this.transient = false,
    required this.child,
  });

  final ConversationCommunity? community;
  final bool transient;
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final opening = useMemoized(
      () => community ?? ConversationCommunity.resolve(context),
      [community],
    );
    final active = opening.active(ref);
    final keepEditor =
        !active &&
        transient &&
        ModalRoute.settingsOf(context) == ConversationCommunity.editSheet;
    if (active || keepEditor) {
      return _ConversationScope(community: opening, child: child);
    }
    if (transient) {
      final route = ModalRoute.of(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted && route != null && route.isActive) {
          ConversationCommunity._retired[route] = true;
          route.navigator?.removeRoute(route);
        }
      });
      return const SizedBox.shrink();
    }
    return FrostedScaffold(
      appBar: const FrostedAppBar(),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Grid.xl),
            child: Semantics(
              liveRegion: true,
              child: Text(
                opening.notice,
                textAlign: TextAlign.center,
                style: context.textTheme.bodyLarge,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Flutter captures inherited themes for dialogs, menus and bottom sheets,
/// including those presented on the root navigator from a conversation pane.
class _ConversationScope extends InheritedTheme {
  const _ConversationScope({required this.community, required super.child});

  final ConversationCommunity community;

  @override
  Widget wrap(BuildContext context, Widget child) => community.transient(child);

  @override
  bool updateShouldNotify(_ConversationScope oldWidget) =>
      community != oldWidget.community;
}

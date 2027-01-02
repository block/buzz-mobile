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

  /// A notification may now own the top route. Complete only this sheet,
  /// letting a lookup above it follow the newly uncovered route.
  static void dismissEditor(BuildContext context, [bool? result]) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      route.navigator?.pop(result);
    } else {
      _retire(route, result);
    }
  }

  static void _retire(Route<dynamic> route, [bool? result]) {
    _retired[route] = true;
    route.navigator?.removeRoute(route, result);
  }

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

  Widget get pausedEditor => _PausedEditor(this);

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

/// The modal covers the community picker. Return without closing the draft.
class _PausedEditor extends HookConsumerWidget {
  const _PausedEditor(this.opening);

  final ConversationCommunity opening;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final switching = useState(false);
    final failed = useState(false);
    final id = opening.communityId;
    final available = communityListProvider.select((list) {
      final members = list.asData?.value;
      if (list.isLoading || members == null) return false;
      return members.any(
        (member) =>
            member.id == id &&
            opening.config.isSameCommunity(
              RelayConfig(baseUrl: member.relayUrl, nsec: member.nsec),
            ),
      );
    });

    Future<void> resume() async {
      if (id == null || switching.value || !ref.read(available)) return;
      switching.value = true;
      failed.value = false;
      try {
        await ref.read(communityListProvider.notifier).switchCommunity(id);
        if (context.mounted) await ref.read(activeCommunityProvider.future);
      } catch (_) {
        if (context.mounted) failed.value = true;
      } finally {
        if (context.mounted) switching.value = false;
      }
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Grid.md),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(liveRegion: true, child: Text(opening.notice)),
            if (id != null && ref.watch(available)) ...[
              const SizedBox(height: Grid.sm),
              FilledButton(
                onPressed: switching.value ? null : resume,
                child: Text('Switch to ${opening.name}'),
              ),
              if (failed.value)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    'Couldn’t switch communities. Try again.',
                    style: context.textTheme.bodySmall?.copyWith(
                      color: context.colors.error,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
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
          ConversationCommunity._retire(route);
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

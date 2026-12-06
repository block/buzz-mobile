import 'package:buzz_extension_api/buzz_extension_api.dart';
import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../mentions/agent_identity_provider.dart';
import '../profile/user_cache_provider.dart';
import '../theme/theme.dart';
import '../utils/string_utils.dart';
import '../widgets/avatar_image.dart';

/// Renders Markdown for extensions.
///
/// Supplied by the app composition root, which owns the message renderer, so
/// shared code does not import a feature. Plain text without it.
final extensionMarkdownProvider = Provider<Widget Function(String text)>(
  (ref) => Text.new,
);

/// [ExtensionWidgets] built from the app's own profile and avatar widgets.
class AppExtensionWidgets implements ExtensionWidgets {
  const AppExtensionWidgets({required Widget Function(String) markdown})
    : _markdown = markdown;

  final Widget Function(String) _markdown;

  @override
  Widget markdown(String text) => _markdown(text);

  @override
  Widget avatar(String pubkey, {double size = 32}) =>
      _ExtensionAvatar(pubkey: pubkey.toLowerCase(), size: size);

  @override
  Widget displayName(String pubkey, {TextStyle? style}) =>
      _ExtensionDisplayName(pubkey: pubkey.toLowerCase(), style: style);
}

class _ExtensionAvatar extends ConsumerWidget {
  const _ExtensionAvatar({required this.pubkey, required this.size});

  final String pubkey;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile =
        ref.watch(userCacheProvider.select((cache) => cache[pubkey])) ??
        ref.read(userCacheProvider.notifier).get(pubkey);
    final knownAgent = ref.watch(
      knownAgentPubkeysProvider.select((agents) => agents.contains(pubkey)),
    );
    final isAgent = knownAgent || (profile?.isAgent ?? false);
    final radius = size / 2;
    return AvatarImage(
      imageUrl: profile?.avatarUrl,
      notificationSender: pubkey,
      radius: radius,
      backgroundColor: context.controlSurface,
      isAgent: isAgent,
      fallback: Text(
        profile?.initial ?? (pubkey.isEmpty ? '?' : pubkey[0].toUpperCase()),
        style: TextStyle(
          fontSize: radius * 0.75,
          fontWeight: FontWeight.w600,
          color: context.colors.onPrimaryContainer,
        ),
      ),
    );
  }
}

class _ExtensionDisplayName extends ConsumerWidget {
  const _ExtensionDisplayName({required this.pubkey, this.style});

  final String pubkey;
  final TextStyle? style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final profile =
        ref.watch(userCacheProvider.select((cache) => cache[pubkey])) ??
        ref.read(userCacheProvider.notifier).get(pubkey);
    return Text(
      profile?.label ?? shortPubkey(pubkey),
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

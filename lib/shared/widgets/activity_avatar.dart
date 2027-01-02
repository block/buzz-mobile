import 'package:flutter/material.dart';

import '../profile/user_profile.dart';
import '../theme/theme.dart';
import 'avatar_image.dart';

class ActivityAvatar extends StatelessWidget {
  final String pubkey;
  final UserProfile? profile;
  final bool isAgent;
  final String? imageUrl;
  final String? fallbackInitial;
  final Color? backgroundColor;
  final bool cacheForNotifications;

  const ActivityAvatar({
    super.key,
    this.imageUrl,
    this.fallbackInitial,
    this.backgroundColor,
    this.cacheForNotifications = false,
    required this.pubkey,
    required this.profile,
    required this.isAgent,
  });

  @override
  Widget build(BuildContext context) {
    final initial =
        fallbackInitial ??
        profile?.initial ??
        (pubkey.isNotEmpty ? pubkey[0].toUpperCase() : '?');
    return AvatarImage(
      imageUrl: imageUrl ?? profile?.avatarUrl,
      radius: activityAvatarSize / 2,
      notificationSender: cacheForNotifications ? pubkey : null,
      backgroundColor: backgroundColor ?? context.controlSurface,
      fallback: Text(
        initial,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w600,
          color: context.colors.onPrimaryContainer,
        ),
      ),
      isAgent: isAgent,
    );
  }
}

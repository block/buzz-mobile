import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../shared/relay/relay.dart';
import '../../shared/profile/user_cache_provider.dart';
import '../../shared/identity_archives/identity_archives.dart';
import '../../shared/verified_profiles/verified_profile_directory.dart';
import '../channels/channel_management_provider.dart';

/// Older statuses store handles as prose and carry no mention keys.
Iterable<String> statusHandles(String text) => RegExp(
  r'(?:^|[\s(\[])(@([\w-]+(?:\.[\w-]+)*))(?![\w@-])',
).allMatches(text).map((match) => match[2]!.toLowerCase()).toSet().take(16);

final statusMentionProvider = FutureProvider.autoDispose
    .family<DirectoryUser?, String>((ref, handle) async {
      final archived = ref.watch(hiddenArchivedIdentitiesProvider);
      final relay = ref.watch(relaySessionProvider.notifier);
      final verifier = ref.watch(verifiedProfilesProvider.notifier);
      final events = await relay.searchProfiles(handle, limit: 32);
      if (!ref.mounted) return null;
      final people = await verifier.searched(events);
      if (!ref.mounted) return null;
      final verified = ref.read(verifiedProfilesProvider);
      final users = directoryUsersFromSearch(
        people,
      ).where((u) => !archived.contains(u.pubkey));
      final canonicalKeys = {
        for (final person in people)
          if (person.profile case final event?
              when ProfileData.fromEvent(event).name?.toLowerCase() == handle)
            person.pubkey,
      };
      final verifiedMatches = users.where((user) {
        final record = verified[user.pubkey];
        return record != null &&
            record.checked &&
            !record.multipleIssuers &&
            record.username.toLowerCase() == handle;
      });
      final handles = users.where(
        (user) => canonicalKeys.contains(user.pubkey),
      );
      final result =
          (verifiedMatches.isNotEmpty
                  ? verifiedMatches
                  : handles.isNotEmpty
                  ? handles
                  : users.where(
                      (user) => user.displayName?.toLowerCase() == handle,
                    ))
              .singleOrNull;
      if (result != null) {
        final event = people
            .firstWhere((person) => person.pubkey == result.pubkey)
            .profile;
        if (event != null) {
          ref.read(userCacheProvider.notifier).cacheProfileEvent(event);
        }
      }
      return result;
    });

import 'dart:async';
import 'package:buzz/features/profile/profile_sheet_layout.dart';
import 'package:buzz/features/profile/user_profile_sheet.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

class _ProfileSession extends RelaySessionNotifier {
  int lookups = 0;
  int statusLookups = 0;
  final status = Completer<List<NostrEvent>>();
  @override
  SessionState build() =>
      const SessionState(status: SessionStatus.disconnected);
  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (filter.kinds.contains(0)) lookups++;
    if (filter.kinds.contains(EventKind.userStatus)) {
      statusLookups++;
      return status.future;
    }
    return [];
  }
}

class _UserCache extends UserCacheNotifier {
  _UserCache(this._initial);

  final Map<String, UserProfile> _initial;
  final reads = <String>[];
  final preloads = <String>[];

  @override
  Map<String, UserProfile> build() => _initial;

  @override
  UserProfile? get(String pubkey) {
    reads.add(pubkey);
    return state[pubkey.toLowerCase()];
  }

  @override
  Future<bool> preload(List<String> pubkeys) async {
    preloads.addAll(pubkeys);
    return true;
  }
}

void main() {
  final scout = 'a' * 64;
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      platform == TargetPlatform.iOS
          ? 'failed native presentation reuses completed profile lookup'
          : 'compact profile clears Android three-button navigation',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 640);
        tester.view.padding = tester.view.viewPadding = const FakeViewPadding(
          bottom: 48,
        );
        addTearDown(tester.view.reset);
        const channel = MethodChannel('buzz/profile_sheet');
        final messenger = tester.binding.defaultBinaryMessenger;
        final session = _ProfileSession();
        final cache = _UserCache({});
        var attempted = false;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'present') {
            attempted = true;
            expect(session.lookups, 1);
            await Future<void>.delayed(const Duration(milliseconds: 100));
            expect(session.statusLookups, 1);
          }
          return call.method == 'prepare';
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              relaySessionProvider.overrideWith(() => session),
              userCacheProvider.overrideWith(() => cache),
            ],
            child: MaterialApp(
              home: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showUserProfileSheet(
                    context,
                    scout,
                    contextualActions: (_) => const SizedBox(height: 320),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 150));
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 60));
        expect(cache.reads, isEmpty);
        expect(cache.preloads, [scout]);
        expect(session.statusLookups, 1);
        session.status.complete([]);
        await tester.pumpAndSettle();
        expect(find.byType(UserProfileSheet), findsOneWidget);
        expect(attempted, platform == TargetPlatform.iOS);
        expect(session.lookups, 1);
        if (platform == TargetPlatform.android) {
          expect(
            tester.getBottomRight(find.byType(ProfileSheetLayout)).dy,
            lessThanOrEqualTo(592),
          );
        }
      },
      variant: TargetPlatformVariant.only(platform),
    );
  }
}

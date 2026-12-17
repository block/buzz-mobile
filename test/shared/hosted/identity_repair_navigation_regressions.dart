part of 'identity_repair_journey_test.dart';

void repairNavigationRegressionJourneys() {
  testWidgets(
    'a landing switcher closes only itself beneath an automatic repair offer',
    (tester) async {
      final strategy = FocusManager.instance.highlightStrategy;
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTouch;
      addTearDown(() => FocusManager.instance.highlightStrategy = strategy);
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('dev.fluttercommunity.plus/connectivity_status'),
          null,
        ),
      );
      for (final reduced in [false, true]) {
        for (final offered in [false, true]) {
          final f = HostedJourneyFixture()..relayAuthEnabled = true;
          await tester.runAsync(
            () => http.runWithClient(() async {
              final landingStarted = Completer<void>();
              final landing = Completer<Rect?>();
              final eligibilityStarted = Completer<void>();
              final eligibility = Completer<void>();
              var flight = false;
              var closed = false;
              try {
                await f.initialize();
                SharedPreferences.setMockInitialValues({});
                final preferences = await SharedPreferences.getInstance();
                f.bound = null;
                f.denyAssertion = false;
                f.offerProfile = false;
                tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
                  const MethodChannel(
                    'dev.fluttercommunity.plus/connectivity_status',
                  ),
                  (_) async => null,
                );
                final first = Community.create(
                  name: 'First',
                  relayUrl: 'wss://one.${HostedEnvironment.communitySuffix}',
                  pubkey: f.keys.public,
                  nsec: f.keys.nsec,
                );
                final second = Community.create(
                  name: 'Second',
                  relayUrl: 'wss://two.${HostedEnvironment.communitySuffix}',
                  pubkey: f.keys.public,
                  nsec: f.keys.nsec,
                );
                final snapshots = ChannelListSnapshotStorage(preferences);
                for (final community in [first, second]) {
                  await snapshots.write(
                    snapshots.capture(f.keys.public, community.relayUrl),
                    const ChannelListSnapshot(channels: [], hiddenDmIds: {}),
                  );
                }
                await f.storage.save(first);
                await f.storage.save(second);
                await f.storage.saveActiveId(first.id);
                await f.mount(
                  tester,
                  openEntry: false,
                  disableAnimations: reduced,
                  preferences: preferences,
                  realChannels: true,
                );
                f.repairEligibilityStatus = 200;
                f.beforeRepairEligibilityReturn = () async {
                  if (!eligibilityStarted.isCompleted) {
                    eligibilityStarted.complete();
                  }
                  await eligibility.future;
                };
                final navigator = Navigator.of(
                  tester.element(find.text('Community home')),
                );
                const bounds = Rect.fromLTWH(20, 20, 36, 36);
                final route = MaterialPageRoute<void>(
                  builder: (context) => MediaQuery(
                    data: MediaQuery.of(
                      context,
                    ).copyWith(disableAnimations: reduced),
                    child: CommunitySwitcherPage(
                      destination: bounds,
                      prepareLanding: () {
                        if (!landingStarted.isCompleted) {
                          landingStarted.complete();
                        }
                        return landing.future;
                      },
                      onFlightChanged: (value) => flight = value,
                      onTransitionProgress: (_) {},
                    ),
                  ),
                );
                unawaited(
                  navigator.push(route).whenComplete(() {
                    flight = false;
                    closed = true;
                  }),
                );
                await f.settle(tester);
                await tester.tap(find.text('Second'));
                for (var i = 0; i < 80 && !landingStarted.isCompleted; i++) {
                  await Future<void>.delayed(Duration.zero);
                  await tester.pump(const Duration(milliseconds: 50));
                }
                expect(
                  landingStarted.isCompleted,
                  isTrue,
                  reason: 'ready for landing, reduced=$reduced',
                );
                expect(flight, isTrue);
                final auth = f.container.read(hostedRelayAuthProvider);
                if (offered) {
                  final config = f.container.read(relayConfigProvider);
                  final used = await auth.headers(config);
                  auth.rejected(config, used['Nostr-Federated-Identity']);
                  f.bound = null;
                  f.denyAssertion = true;
                  await expectLater(
                    auth.headers(
                      f.container.read(relayConfigProvider),
                      fresh: true,
                    ),
                    throwsA(AccountFailure.denied),
                  );
                  for (
                    var i = 0;
                    i < 16 && !eligibilityStarted.isCompleted;
                    i++
                  ) {
                    await Future<void>.delayed(Duration.zero);
                    await tester.pump();
                  }
                  expect(eligibilityStarted.isCompleted, isTrue);
                }
                if (!reduced) {
                  landing.complete(bounds);
                  for (var i = 0; i < 4; i++) {
                    await Future<void>.delayed(Duration.zero);
                    await tester.pump();
                  }
                  await tester.pump(const Duration(milliseconds: 500));
                  expect(
                    route.isActive,
                    isTrue,
                    reason: 'offer is injected during the animated landing',
                  );
                }
                if (offered) {
                  eligibility.complete();
                  // Build the pushed offer without settling the still-landing route.
                  for (var i = 0; i < 8; i++) {
                    await Future<void>.delayed(Duration.zero);
                    await tester.pump();
                  }
                  expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
                  expect(find.text('Re-pair your identity'), findsOneWidget);
                  expect(route.isCurrent, isFalse);
                }
                if (reduced) landing.complete(bounds);
                await f.settle(tester);
                for (var i = 0; i < 40 && route.isActive; i++) {
                  await Future<void>.delayed(Duration.zero);
                  await tester.pump(const Duration(milliseconds: 20));
                }
                expect(
                  route.isActive,
                  isFalse,
                  reason:
                      'own switcher removed, reduced=$reduced offered=$offered',
                );
                expect(closed, isTrue);
                expect(
                  flight,
                  isFalse,
                  reason: 'owner flight cleanup completed',
                );

                if (offered) {
                  expect(
                    f.flow.problem,
                    HostedFlowProblem.repairConfirmation,
                    reason: 'landing must not decline the offer',
                  );
                  expect(find.text('Re-pair your identity'), findsOneWidget);
                  expect(await f.store.refusedKeys(), isEmpty);
                  await f.flow.leave();
                  await f.settle(tester);
                }
                expect(
                  find.text('Community home').hitTestable(),
                  findsOneWidget,
                );
                expect(tester.takeException(), isNull);
              } finally {
                if (!landing.isCompleted) landing.complete(null);
                if (!eligibility.isCompleted) eligibility.complete();
                await f.dispose(tester);
              }
            }, f.client),
          );
        }
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'overlapping offers remember a negative reply before a later saved-key read completes',
    (tester) async {
      for (final status in [404, 503]) {
        final f = _Fixture();
        await f.initialize();
        final firstHeld = Completer<void>();
        final firstStarted = Completer<void>();
        final secondHeld = Completer<void>();
        final secondStarted = Completer<void>();
        try {
          f.eligibilityStatus = status;
          final firstLock = f.store.withKeys((_) async {
            firstStarted.complete();
            await firstHeld.future;
          });
          await firstStarted.future;
          final first = f.flow.offerReconnectRepair(
            'owner',
            f.keys.public,
            f.activeRelay,
          );
          await tester.pump();
          final secondLock = f.store.withKeys((_) async {
            secondStarted.complete();
            await secondHeld.future;
          });
          await tester.pump();
          final second = f.flow.offerReconnectRepair(
            'owner',
            f.keys.public,
            f.activeRelay,
          );
          await tester.pump();
          firstHeld.complete();
          await firstLock;
          await secondStarted.future;
          await first;
          expect(f.count('/repair-eligibility'), 1);
          secondHeld.complete();
          await secondLock;
          await second;
          expect(
            f.count('/repair-eligibility'),
            1,
            reason: 'late key read must recheck suppression',
          );
        } finally {
          if (!firstHeld.isCompleted) firstHeld.complete();
          if (!secondHeld.isCompleted) secondHeld.complete();
          await f.dispose();
        }
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'accepted browser callbacks relinquish automatic offer ownership',
    (tester) async {
      for (final outcome in ['retry', 'restart']) {
        final f = _Fixture();
        await f.initialize();
        try {
          f.eligibilityStatus = 200;
          if (outcome == 'restart') {
            await f.flow.offerReconnectRepair(
              'owner',
              f.keys.public,
              f.activeRelay,
            );
            await f.flow.repairIdentity();
          } else {
            await f.flow.reconnectAccount();
          }
          await f.restart();
          await f.flow.offerReconnectRepair(
            'owner',
            f.keys.public,
            f.activeRelay,
          );
          expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
          if (outcome == 'restart') {
            f.actionState = 'expired';
          } else {
            f.eligibilityStatus = 503;
          }
          await f.returnFromLogin(tester, repair: outcome == 'restart');
          final shown = f.flow.problem;
          expect(
            shown,
            outcome == 'restart'
                ? HostedFlowProblem.repairRestart
                : HostedFlowProblem.retry,
          );
          f.activeRelay = 'https://other.${HostedEnvironment.communitySuffix}';
          f.flow.activeRelayChanged(f.activeRelay);
          expect(f.flow.stage, HostedFlowStage.blocked);
          expect(
            f.flow.problem,
            shown,
            reason: 'accepted callback is account-level work',
          );
        } finally {
          await f.dispose();
        }
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'automatic presentation owns a newer generation than an unfinished leave',
    (tester) async {
      final f = _Fixture();
      await f.initialize();
      final cancelStarted = Completer<void>();
      final cancel = Completer<void>();
      try {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('buzz/browser_auth'),
          (call) async {
            if (call.method == 'cancel') {
              if (!cancelStarted.isCompleted) cancelStarted.complete();
              await cancel.future;
            }
            return null;
          },
        );
        final leaving = f.flow.leave();
        await tester.pump();
        expect(cancelStarted.isCompleted, isTrue);
        f.eligibilityStatus = 200;
        await f.flow.offerReconnectRepair(
          'owner',
          f.keys.public,
          f.activeRelay,
        );
        expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
        cancel.complete();
        await leaving;
        expect(f.flow.stage, HostedFlowStage.blocked);
        expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
      } finally {
        if (!cancel.isCompleted) cancel.complete();
        await f.dispose();
      }
    },
    skip: !HostedEnvironment.enabled,
  );
}

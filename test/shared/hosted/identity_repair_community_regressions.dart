part of 'identity_repair_journey_test.dart';

Future<({Community first, Community second})> _mountRepairCommunities(
  HostedJourneyFixture f,
  WidgetTester tester,
) async {
  await f.initialize();
  f.bound = null;
  f.denyAssertion = true;
  f.offerProfile = false;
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
  await f.storage.save(first);
  await f.storage.save(second);
  await f.storage.saveActiveId(first.id);
  await f.mount(tester, openEntry: false);
  return (first: first, second: second);
}

void repairCommunityRegressionJourneys() {
  testWidgets(
    'automatic offers withdraw across real switch cleanup and joined links',
    (tester) async {
      for (final navigation in ['switch', 'joined link']) {
        for (final reply in ['already offered', 'during cleanup']) {
          final f = HostedJourneyFixture()..relayAuthEnabled = true;
          await tester.runAsync(
            () => http.runWithClient(() async {
              final probeStarted = Completer<void>();
              final probeReply = Completer<void>();
              final cleanupStarted = Completer<void>();
              final cleanup = Completer<void>();
              void Function()? unregister;
              try {
                final communities = await _mountRepairCommunities(f, tester);
                f.repairEligibilityStatus = 200;
                if (reply == 'during cleanup') {
                  f.beforeRepairEligibilityReturn = () async {
                    if (!probeStarted.isCompleted) probeStarted.complete();
                    await probeReply.future;
                  };
                }
                final auth = f.container.read(hostedRelayAuthProvider);
                final config = f.container.read(relayConfigProvider);
                await expectLater(
                  auth.headers(config),
                  throwsA(AccountFailure.denied),
                );
                if (reply == 'during cleanup') {
                  await probeStarted.future;
                } else {
                  await f.settle(tester);
                  expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
                }
                unregister = f.container
                    .read(communityTransitionProvider)
                    .register(() async {
                      if (!cleanupStarted.isCompleted) {
                        cleanupStarted.complete();
                      }
                      await cleanup.future;
                    });
                final switching = navigation == 'switch'
                    ? f.container
                          .read(communityListProvider.notifier)
                          .switchCommunity(communities.second.id)
                    : f.link(tester, 'two', invite: false);
                await cleanupStarted.future;
                expect(
                  relayIdentity(f.container.read(relayConfigProvider).baseUrl),
                  relayIdentity(communities.first.relayUrl),
                );
                if (reply == 'during cleanup') {
                  probeReply.complete();
                  await f.settle(tester);
                  // The old relay is still active until awaited cleanup finishes.
                  expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
                }
                cleanup.complete();
                await switching;
                await f.settle(tester);
                expect(
                  relayIdentity(f.container.read(relayConfigProvider).baseUrl),
                  relayIdentity(communities.second.relayUrl),
                );
                expect(
                  f.flow.stage,
                  HostedFlowStage.idle,
                  reason: '$navigation / $reply',
                );
                expect(f.flow.canRepairIdentity, isFalse);
                expect(find.text('Re-pair your identity'), findsNothing);
                expect(await f.store.refusedKeys(), isEmpty);
                unregister();
                unregister = null;
                f.beforeRepairEligibilityReturn = null;
                await f.container
                    .read(communityListProvider.notifier)
                    .switchCommunity(communities.first.id);
                await f.settle(tester);
                await expectLater(
                  auth.headers(config),
                  throwsA(AccountFailure.denied),
                );
                await f.settle(tester);
                expect(
                  f.flow.problem,
                  HostedFlowProblem.repairConfirmation,
                  reason: 'switching away must not record a decline',
                );
                expect(f.sent('/repair-eligibility'), hasLength(2));
              } finally {
                if (!probeReply.isCompleted) probeReply.complete();
                if (!cleanup.isCompleted) cleanup.complete();
                unregister?.call();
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
    'community probes share key data and remember negative replies after switching away',
    (tester) async {
      for (final row in [
        for (final status in [200, 404, 503])
          for (final second in [false, true]) (status: status, second: second),
      ]) {
        final status = row.status;
        final f = HostedJourneyFixture()..relayAuthEnabled = true;
        await tester.runAsync(
          () => http.runWithClient(() async {
            final started = Completer<void>();
            final reply = Completer<void>();
            try {
              final communities = await _mountRepairCommunities(f, tester);
              f.repairEligibilityStatus = status;
              f.beforeRepairEligibilityReturn = () async {
                if (!started.isCompleted) started.complete();
                await reply.future;
              };
              final auth = f.container.read(hostedRelayAuthProvider);
              final first = f.container.read(relayConfigProvider);
              await expectLater(
                auth.headers(first),
                throwsA(AccountFailure.denied),
              );
              await started.future;
              await f.container
                  .read(communityListProvider.notifier)
                  .switchCommunity(communities.second.id);
              await f.settle(tester);
              final second = f.container.read(relayConfigProvider);
              if (row.second) {
                await expectLater(
                  auth.headers(second),
                  throwsA(AccountFailure.denied),
                );
                await f.settle(tester);
              }
              expect(
                f.sent('/repair-eligibility'),
                hasLength(1),
                reason: 'dedupe follows session/account/key, not relay',
              );
              reply.complete();
              await f.settle(tester);
              expect(
                f.flow.stage,
                status == 200 && row.second
                    ? HostedFlowStage.blocked
                    : HostedFlowStage.idle,
              );
              if (status == 200 && row.second) {
                expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
              }
              f.beforeRepairEligibilityReturn = null;
              await f.container
                  .read(communityListProvider.notifier)
                  .switchCommunity(communities.first.id);
              await f.settle(tester);
              expect(f.flow.stage, HostedFlowStage.idle);
              await expectLater(
                auth.headers(first),
                throwsA(AccountFailure.denied),
              );
              await f.settle(tester);
              expect(
                f.sent('/repair-eligibility'),
                hasLength(status == 200 ? 2 : 1),
              );
              expect(
                f.flow.stage,
                status == 200 ? HostedFlowStage.blocked : HostedFlowStage.idle,
              );
            } finally {
              if (!reply.isCompleted) reply.complete();
              await f.dispose(tester);
            }
          }, f.client),
        );
      }
      for (final reset in ['retry', 'bind']) {
        final f = HostedJourneyFixture()..relayAuthEnabled = true;
        await tester.runAsync(
          () => http.runWithClient(() async {
            final oldStarted = Completer<void>();
            final replacementStarted = Completer<void>();
            final oldReply = Completer<void>();
            final replacementReply = Completer<void>();
            var reads = 0;
            try {
              await _mountRepairCommunities(f, tester);
              f.beforeRepairEligibilityReturn = () async {
                reads++;
                if (reads == 1) {
                  oldStarted.complete();
                  await oldReply.future;
                  f.repairEligibilityStatus = 404;
                } else {
                  if (!replacementStarted.isCompleted) {
                    replacementStarted.complete();
                  }
                  await replacementReply.future;
                  f.repairEligibilityStatus = 200;
                }
              };
              final auth = f.container.read(hostedRelayAuthProvider);
              final config = f.container.read(relayConfigProvider);
              Future<void> denied() async {
                await expectLater(
                  auth.headers(config),
                  throwsA(AccountFailure.denied),
                );
                await f.settle(tester);
              }

              await denied();
              expect(oldStarted.isCompleted, isTrue);
              if (reset == 'retry') {
                f.flow.retryRepairOffers();
              } else {
                f.flow.identityBound(f.subject, f.keys.public);
              }
              await denied();
              expect(
                replacementStarted.isCompleted,
                isTrue,
                reason: '$reset retires the old read',
              );
              expect(f.sent('/repair-eligibility'), hasLength(2));
              oldReply.complete();
              await f.settle(tester);
              expect(f.flow.stage, HostedFlowStage.idle);
              await denied();
              expect(
                f.sent('/repair-eligibility'),
                hasLength(2),
                reason: 'old completion must not erase the shared replacement',
              );
              replacementReply.complete();
              await f.settle(tester);
              expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            } finally {
              if (!oldReply.isCompleted) oldReply.complete();
              if (!replacementReply.isCompleted) replacementReply.complete();
              await f.dispose(tester);
            }
          }, f.client),
        );
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'account repair and explicit rechecks are not withdrawn on community changes',
    (tester) async {
      for (final entry in ['verify', 'explicit recheck']) {
        final f = HostedJourneyFixture()..relayAuthEnabled = true;
        await tester.runAsync(
          () => http.runWithClient(() async {
            final started = Completer<void>();
            final reply = Completer<void>();
            try {
              final communities = await _mountRepairCommunities(f, tester);
              if (entry == 'verify') {
                f.repairEligibilityStatus = 200;
                f.bindStatus = 409;
                f.rejectedBindings.add(f.keys.public);
                await f.flow.signInAccount();
                await f.settle(tester);
                expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
              } else {
                f.repairEligibilityStatus = 429;
                final auth = f.container.read(hostedRelayAuthProvider);
                await expectLater(
                  auth.headers(f.container.read(relayConfigProvider)),
                  throwsA(AccountFailure.denied),
                );
                await f.settle(tester);
                expect(f.flow.problem, HostedFlowProblem.repairWaiting);
              }
              Future<void>? checking;
              if (entry == 'explicit recheck') {
                f.repairEligibilityStatus = 200;
                f.beforeRepairEligibilityReturn = () async {
                  if (!started.isCompleted) started.complete();
                  await reply.future;
                };
                checking = f.flow.repairIdentity();
                await started.future;
              }
              await f.container
                  .read(communityListProvider.notifier)
                  .switchCommunity(communities.second.id);
              await tester.pump();
              await tester.pump();
              expect(
                relayIdentity(f.container.read(relayConfigProvider).baseUrl),
                relayIdentity(communities.second.relayUrl),
              );
              if (entry == 'explicit recheck') {
                expect(f.flow.stage, HostedFlowStage.working);
                reply.complete();
                await checking;
              }
              await f.settle(tester);
              expect(f.flow.stage, HostedFlowStage.blocked, reason: entry);
              expect(
                f.flow.problem,
                HostedFlowProblem.repairConfirmation,
                reason: entry,
              );
              expect(await f.store.refusedKeys(), isEmpty);
            } finally {
              if (!reply.isCompleted) reply.complete();
              await f.dispose(tester);
            }
          }, f.client),
        );
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'eligibility presentation does not restore stale shared request metadata',
    (tester) async {
      final f = _Fixture();
      await f.initialize();
      final started = Completer<void>();
      final reply = Completer<void>();
      try {
        f.plainVerifyHttp = 409;
        f.plainVerifyCode = 'pubkey_retired';
        f.eligibilityStatus = 200;
        f.beforeEligibility = () async {
          started.complete();
          await reply.future;
        };
        final entry = f.flow.signInAccount();
        await tester.pump();
        await tester.pump();
        expect(started.isCompleted, isTrue);
        f.listHttp = 422;
        await expectLater(
          f.account.post('/v1/buzz/known-communities/list', {}),
          throwsA(AccountFailure.rejected),
        );
        final latest = f.account.lastRejectedRequest;
        expect(latest?.path, '/v1/buzz/known-communities/list');
        reply.complete();
        await tester.pumpAndSettle();
        await entry;
        expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
        expect(f.flow.canChooseDifferentIdentity, isTrue);
        expect(f.account.lastRejectedRequest, latest);
      } finally {
        if (!reply.isCompleted) reply.complete();
        await f.dispose();
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'reconnect repair Retry keeps its key and verified action without a fresh account login',
    (tester) async {
      for (final phase in [
        'action start',
        'restart start',
        'verified action',
        'expired session',
        'saved key changed',
      ]) {
        final f = _Fixture();
        await f.initialize();
        final auth = HostedRelayAuth(
          f.account,
          enabled: true,
          discover: (_) async => true,
          onUnboundSavedIdentity: (subject, pubkey, relay) =>
              unawaited(f.flow.offerReconnectRepair(subject, pubkey, relay)),
        );
        try {
          f.eligibilityStatus = 200;
          await f.flow.reconnectAccount();
          await f.returnFromLogin(tester, repair: false);
          await expectLater(
            auth.headers(
              RelayConfig(baseUrl: f.activeRelay, nsec: f.keys.nsec),
            ),
            throwsA(AccountFailure.denied),
          );
          await tester.pumpAndSettle();
          expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
          if (phase == 'action start' || phase == 'saved key changed') {
            f.startHttp = 503;
            await f.flow.repairIdentity();
          } else {
            await f.flow.repairIdentity();
            if (phase == 'restart start') {
              f.expireRepair = true;
              await f.returnFromLogin(tester);
              expect(f.flow.problem, HostedFlowProblem.repairRestart);
              f.expireRepair = false;
              f.startHttp = 503;
              await f.flow.repairIdentity();
            } else {
              f.statusHttp = 503;
              await f.returnFromLogin(tester);
            }
          }
          expect(f.flow.problem, HostedFlowProblem.retry, reason: phase);
          final logins = f.logins.length;
          final starts = f.count('/actions/start');
          f.startHttp = 200;
          f.statusHttp = 200;
          if (phase == 'expired session') {
            f.beforeMe = f.account.clearLocalSession;
          }
          if (phase == 'saved key changed') await f.swapSavedKey();
          final retry = f.flow.retry();
          await tester.pumpAndSettle();
          await retry;
          if (phase == 'expired session') {
            expect(f.flow.stage, HostedFlowStage.signIn);
            expect(f.logins, hasLength(logins + 1));
            expect(
              f.logins.last.queryParameters.containsKey(
                'nostr_identity_action_id',
              ),
              isFalse,
            );
          } else {
            expect(f.logins, hasLength(logins), reason: phase);
            if (phase == 'verified action') {
              expect(f.flow.stage, HostedFlowStage.complete);
              expect(f.bound, f.keys.public);
              expect(f.count('/actions/start'), starts);
              expect(
                f.requests
                    .lastWhere((r) => r.path.endsWith('/actions/status'))
                    .body['action_id'],
                _Fixture.actionId,
              );
              expect(
                f.requests
                    .lastWhere((r) => r.path.endsWith('/challenge'))
                    .body['nostr_identity_action_id'],
                _Fixture.actionId,
              );
            } else if (phase == 'saved key changed') {
              expect(f.flow.problem, HostedFlowProblem.identityMismatch);
            } else {
              expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
              expect(f.flow.canRepairIdentity, isTrue);
            }
          }
          expect(await f.store.refusedKeys(), isEmpty);
        } finally {
          auth.dispose();
          await f.dispose();
        }
      }
    },
    skip: !HostedEnvironment.enabled,
  );
}

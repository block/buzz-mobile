part of 'identity_repair_journey_test.dart';

void repairRegressionJourneys() {
  testWidgets(
    'app wiring keeps advisory declines and unavailable results session-local',
    (tester) async {
      final f = HostedJourneyFixture()..relayAuthEnabled = true;
      await tester.runAsync(
        () => http.runWithClient(() async {
          try {
            await f.initialize();
            final firstSubject = f.subject;
            f.offerProfile = false;
            f.rows.add(f.row('one'));
            f.repairEligibilityStatus = 200;
            final community = Community.create(
              name: 'Example',
              relayUrl: 'wss://one.${HostedEnvironment.communitySuffix}',
              pubkey: f.keys.public,
              nsec: f.keys.nsec,
            );
            await f.storage.save(community);
            await f.storage.saveActiveId(community.id);
            await f.mount(tester, openEntry: false);
            final auth = f.container.read(hostedRelayAuthProvider);
            final account = f.container.read(builderlabAccountProvider);
            final config = RelayConfig(
              baseUrl: 'https://one.${HostedEnvironment.communitySuffix}',
              nsec: f.keys.nsec,
            );
            Future<void> refused() async {
              await expectLater(
                auth.headers(config),
                throwsA(AccountFailure.denied),
              );
              await f.settle(tester);
            }

            await f.flow.signInAccount();
            await f.settle(tester);
            await f.flow.addSelectedCommunities();
            await f.settle(tester);
            expect(f.flow.stage, HostedFlowStage.complete);
            expect(f.flow.addedCommunityCount, 1);
            f.flow.pairedSensitiveActionPolicy = SensitiveActionPolicy.enabled;
            final cached = auth.cachedHeaders(
              config,
            )?['Nostr-Federated-Identity'];
            auth.rejected(config, cached, terminal: true);
            f.bound = null;
            f.denyAssertion = true;
            await refused();
            // No callback is hand-wired here: createHostedFlow must install it.
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            expect(f.flow.canChangeCommunities, isFalse);
            expect(f.flow.addedCommunityCount, 0);
            expect(f.flow.pairedSensitiveActionPolicy, isNull);
            expect(find.text('Back to choices'), findsNothing);
            await tester.tap(find.byTooltip('Back').hitTestable());
            await f.settle(tester);
            expect(f.flow.stage, HostedFlowStage.idle);
            expect(find.text('Use a different account'), findsOneWidget);
            final declinedProbes = f.sent('/repair-eligibility').length;
            await refused();
            expect(f.flow.stage, HostedFlowStage.idle);
            expect(f.sent('/repair-eligibility'), hasLength(declinedProbes));
            // Another saved key in this account is not covered by the decline.
            final slot =
                '${AccountIdentityStore.storageKey}_subject_${base64Url.encode(utf8.encode(f.subject))}';
            final original = await const FlutterSecureStorage().read(key: slot);
            expect(original, isNotNull);
            await const FlutterSecureStorage().delete(key: slot);
            await f.store.create(f.secondKeys.nsec);
            await f.store.confirmBackup(
              BackupReceipt(
                backend: HostedEnvironment.origin.origin,
                subject: f.subject,
                pubkey: f.secondKeys.public,
                backupId: 'second-backup',
              ),
            );
            await expectLater(
              auth.headers(
                RelayConfig(baseUrl: config.baseUrl, nsec: f.secondKeys.nsec),
              ),
              throwsA(AccountFailure.denied),
            );
            await f.settle(tester);
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            await f.flow.leave();
            await const FlutterSecureStorage().write(
              key: slot,
              value: original,
            );
            await refused();
            expect(f.flow.stage, HostedFlowStage.idle);
            final retryProbes = f.sent('/repair-eligibility').length;
            await f.tap(tester, 'Retry');
            await f.settle(tester);
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            expect(f.sent('/repair-eligibility'), hasLength(retryProbes + 1));
            await f.flow.leave();
            f.flow.retryRepairOffers();
            f.repairEligibilityStatus = 404;
            final probeStarted = Completer<void>();
            final probeResponse = Completer<void>();
            f.beforeRepairEligibilityReturn = () async {
              probeStarted.complete();
              await probeResponse.future;
            };
            final checking = refused();
            await probeStarted.future;
            // A retry also supersedes an older unavailable probe still in flight.
            f.flow.retryRepairOffers();
            probeResponse.complete();
            await checking;
            await f.settle(tester);
            f.beforeRepairEligibilityReturn = null;
            final supersededProbes = f.sent('/repair-eligibility').length;
            await refused();
            expect(
              f.sent('/repair-eligibility'),
              hasLength(supersededProbes + 1),
            );
            expect(f.flow.stage, HostedFlowStage.idle);
            final unavailableProbes = f.sent('/repair-eligibility').length;
            await refused();
            expect(f.sent('/repair-eligibility'), hasLength(unavailableProbes));
            // A successful binding/assertion clears the remembered 404.
            f.bound = f.keys.public;
            f.denyAssertion = false;
            final headers = await auth.headers(config);
            auth.rejected(
              config,
              headers['Nostr-Federated-Identity'],
              terminal: true,
            );
            f.bound = null;
            f.denyAssertion = true;
            f.repairEligibilityStatus = 200;
            await refused();
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            expect(
              f.sent('/repair-eligibility'),
              hasLength(unavailableProbes + 1),
            );
            await f.flow.leave();
            // Sign-out/account change cannot inherit another account's decline.
            await account.clearLocalSession();
            f.subject = 'another-owner';
            final other = f.store.forSubject(f.subject);
            await other.create(f.keys.nsec);
            await other.confirmBackup(
              BackupReceipt(
                backend: HostedEnvironment.origin.origin,
                subject: f.subject,
                pubkey: f.keys.public,
                backupId: 'other-backup',
              ),
            );
            await account.exchange(code: 'other-account', verifier: 'v' * 43);
            await refused();
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            await f.flow.leave();
            await account.clearLocalSession();
            f.subject = firstSubject;
            await account.exchange(
              code: 'original-account',
              verifier: 'v' * 43,
            );
            await refused();
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            await f.flow.leave();
            for (final fault in [
              '403',
              '404',
              '409',
              '422',
              '503',
              'timeout',
              'transport',
              'unexpected',
            ]) {
              f.flow.retryRepairOffers();
              f.repairEligibilityStatus = int.tryParse(fault) ?? 200;
              f.repairEligibilityState = fault == 'unexpected'
                  ? 'unavailable'
                  : 'eligible';
              f.repairEligibilityFailure = fault == 'timeout'
                  ? TimeoutException('probe')
                  : fault == 'transport'
                  ? http.ClientException('probe')
                  : null;
              final before = f.sent('/repair-eligibility').length;
              final rejection = account.lastRejectedRequest;
              await refused();
              expect(f.flow.stage, HostedFlowStage.idle, reason: fault);
              expect(
                account.lastRejectedRequest,
                rejection,
                reason: 'probe metadata is request-local',
              );
              expect(
                f.sent('/repair-eligibility'),
                hasLength(before + 1),
                reason: fault,
              );
              await refused();
              expect(
                f.sent('/repair-eligibility'),
                hasLength(before + 1),
                reason: fault,
              );
            }
            f.repairEligibilityFailure = null;
            f.repairEligibilityStatus = 200;
            f.repairEligibilityState = 'eligible';
            for (final point in ['before probe', 'during probe']) {
              f.flow.retryRepairOffers();
              f.container
                  .read(relayConfigProvider.notifier)
                  .update(baseUrl: config.baseUrl, nsec: config.nsec);
              final started = Completer<void>();
              final response = Completer<void>();
              Future<void> hold() async {
                started.complete();
                await response.future;
              }

              if (point == 'before probe') {
                f.beforeAssertionReturn = hold;
              } else {
                f.beforeRepairEligibilityReturn = hold;
              }
              final before = f.sent('/repair-eligibility').length;
              final pending = refused();
              await started.future;
              final otherRelay =
                  'https://other.${HostedEnvironment.communitySuffix}';
              f.container
                  .read(relayConfigProvider.notifier)
                  .update(baseUrl: otherRelay, nsec: config.nsec);
              response.complete();
              await pending;
              f.beforeAssertionReturn = null;
              f.beforeRepairEligibilityReturn = null;
              await f.settle(tester);
              expect(f.flow.stage, HostedFlowStage.idle, reason: point);
              expect(
                f.sent('/repair-eligibility'),
                hasLength(before + (point == 'before probe' ? 0 : 1)),
              );
            }
            await expectLater(
              auth.headers(f.container.read(relayConfigProvider)),
              throwsA(AccountFailure.denied),
            );
            await f.settle(tester);
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
          } finally {
            await f.dispose(tester);
          }
        }, f.client),
      );
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'pending eligibility leaves both queues free and expires after five seconds',
    (tester) async {
      for (final entry in ['reconnect', 'verify']) {
        final f = _Fixture();
        await f.initialize();
        final response = Completer<void>();
        final started = Completer<void>();
        f.eligibilityStatus = 200;
        f.beforeEligibility = () async {
          started.complete();
          await response.future;
        };
        Future<void>? original;
        HostedRelayAuth? auth;
        try {
          if (entry == 'reconnect') {
            await f.flow.reconnectAccount();
            await f.returnFromLogin(tester, repair: false);
            auth = HostedRelayAuth(
              f.account,
              enabled: true,
              discover: (_) async => true,
              onUnboundSavedIdentity: (subject, pubkey, relay) => unawaited(
                f.flow.offerReconnectRepair(subject, pubkey, relay),
              ),
            );
            await expectLater(
              auth.headers(
                RelayConfig(baseUrl: f.activeRelay, nsec: f.keys.nsec),
              ),
              throwsA(AccountFailure.denied),
            );
          } else {
            f.plainVerifyHttp = 409;
            f.plainVerifyCode = 'pubkey_retired';
            original = f.flow.signInAccount();
          }
          await tester.pump();
          await tester.pump();
          expect(started.isCompleted, isTrue, reason: entry);
          var accountDone = false;
          final accountCall = f.account
              .post('/v1/buzz/known-communities/list', {})
              .then((_) {
                accountDone = true;
              });
          await tester.pump();
          await tester.pump();
          expect(
            accountDone,
            isTrue,
            reason: '$entry probe must not occupy the account queue',
          );
          await accountCall;
          var loginDone = false;
          final login = f.flow.reconnectAccount(changeAccount: true).then((_) {
            loginDone = true;
          });
          await tester.pump();
          await tester.pump();
          expect(
            loginDone,
            isTrue,
            reason: '$entry probe must not occupy the flow queue',
          );
          await login;
          expect(f.account.account, isNull);
          expect(f.flow.stage, HostedFlowStage.signIn);
          response.complete();
          await tester.pumpAndSettle();
          await original;
          expect(
            f.flow.stage,
            HostedFlowStage.signIn,
            reason: 'late result cannot replace the new sign-in',
          );
          expect(await f.store.refusedKeys(), isEmpty);
        } finally {
          if (!response.isCompleted) response.complete();
          auth?.dispose();
          await f.dispose();
        }
      }
      final f = _Fixture();
      await f.initialize();
      final response = Completer<void>();
      try {
        f.beforeEligibility = () => response.future;
        final rejection = (
          path: '/v1/buzz/nostr-identities/verify',
          status: 409,
          reason: 'pubkey_retired',
        );
        f.account.lastRejectedRequest = rejection;
        IdentityRepairEligibility? result;
        final pending = f.account
            .repairEligibility(f.keys.public, expectedSubject: 'owner')
            .then((value) {
              result = value;
            });
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));
        expect(result, isNull);
        await tester.pump(const Duration(seconds: 1));
        expect(
          result,
          isNotNull,
          reason: 'eligibility must finish within five seconds',
        );
        await pending;
        expect(result?.state, IdentityRepairEligibilityState.failed);
        expect(f.account.lastRejectedRequest, rejection);
      } finally {
        response.complete();
        await tester.pump();
        await f.dispose();
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'late relay acquisitions and probe results stay with the active community',
    (tester) async {
      for (final point in [
        'before probe',
        'during probe',
        'same-key bind',
        'other-key bind',
        'session refresh',
      ]) {
        final f = _Fixture();
        await f.initialize();
        final response = Completer<void>();
        final started = Completer<void>();
        final auth = HostedRelayAuth(
          f.account,
          enabled: true,
          discover: (_) async => true,
          onUnboundSavedIdentity: (subject, pubkey, relay) =>
              unawaited(f.flow.offerReconnectRepair(subject, pubkey, relay)),
        );
        try {
          f.eligibilityStatus = 200;
          if (point == 'before probe') {
            f.beforeCurrent = () async {
              started.complete();
              await response.future;
            };
          } else {
            f.beforeEligibility = () async {
              started.complete();
              await response.future;
            };
          }
          final firstRelay = f.activeRelay;
          Object? failure;
          final acquisition = auth
              .headers(RelayConfig(baseUrl: firstRelay, nsec: f.keys.nsec))
              .then<void>(
                (_) {},
                onError: (Object error) {
                  failure = error;
                },
              );
          await tester.pump();
          await tester.pump();
          expect(started.isCompleted, isTrue, reason: point);
          if (point.endsWith('bind')) {
            f.flow.identityBound(
              'owner',
              point == 'same-key bind' ? f.keys.public : '0' * 64,
            );
          } else if (point == 'session refresh') {
            final epoch = f.account.sessionChanges.value;
            var refreshed = false;
            final refresh = f.account.restore().then((_) {
              refreshed = true;
            });
            await tester.pump();
            await tester.pump();
            expect(refreshed, isTrue);
            await refresh;
            expect(f.account.sessionChanges.value, epoch);
          } else {
            f.activeRelay =
                'https://other.${HostedEnvironment.communitySuffix}';
          }
          response.complete();
          await acquisition;
          await tester.pumpAndSettle();
          expect(failure, AccountFailure.denied);
          expect(
            f.count('/repair-eligibility'),
            point == 'before probe' ? 0 : 1,
          );
          if (point == 'other-key bind' || point == 'session refresh') {
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
          } else {
            expect(f.flow.stage, HostedFlowStage.idle, reason: point);
          }
          if (!point.endsWith('bind') && point != 'session refresh') {
            f.beforeCurrent = null;
            f.beforeEligibility = null;
            await expectLater(
              auth.headers(
                RelayConfig(baseUrl: f.activeRelay, nsec: f.keys.nsec),
              ),
              throwsA(AccountFailure.denied),
            );
            await tester.pumpAndSettle();
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
          }
        } finally {
          if (!response.isCompleted) response.complete();
          auth.dispose();
          await f.dispose();
        }
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets(
    'relay repair signals preserve legacy issuance and denial scope',
    (tester) async {
      for (final entry in [
        'legacy',
        'refused',
        'no receipt',
        'unavailable',
        'different key',
        'different binding',
        'current denied',
        'current throttled',
        'organization',
        'background',
        'changed session',
        'same-session refresh',
        'same-session refresh denied',
      ]) {
        final f = _Fixture();
        await f.initialize(backedUp: entry != 'no receipt');
        final signals = <({String subject, String pubkey})>[];
        final organization = entry == 'organization';
        final succeeds =
            entry == 'legacy' ||
            entry == 'same-session refresh' ||
            organization;
        final refreshing = entry.startsWith('same-session refresh');
        Completer<void>? readGate;
        Future<void>? heldRead;
        Future<void>? refreshed;
        final epoch = f.account.sessionChanges.value;
        final originalSession = f.account.account;
        final auth = HostedRelayAuth(
          f.account,
          enabled: true,
          organization: organization ? f.account : null,
          organizationRelay: (_) => organization,
          discover: (_) async => true,
          onUnboundSavedIdentity: (subject, pubkey, relay) =>
              signals.add((subject: subject, pubkey: pubkey)),
        );
        try {
          f.assertionHttp = entry == 'unavailable'
              ? 503
              : succeeds
              ? 200
              : 403;
          if (entry == 'different binding') f.bound = '0' * 64;
          if (entry == 'current denied') f.currentHttp = 403;
          if (entry == 'current throttled') f.currentHttp = 429;
          if (entry == 'changed session') {
            f.beforeAssertion = f.account.clearLocalSession;
          }
          if (refreshing) {
            final gate = readGate = Completer<void>();
            heldRead = f.store.withKeys<void>((_) => gate.future);
            f.beforeCurrent = () async {
              f.beforeCurrent = null;
              refreshed = f.account.restore().then<void>((_) {}).whenComplete(
                () {
                  if (!gate.isCompleted) gate.complete();
                },
              );
            };
          }
          final config = RelayConfig(
            baseUrl: 'https://team.${HostedEnvironment.communitySuffix}',
            nsec: entry == 'different key'
                ? nostr.Keys('2'.padLeft(64, '0')).nsec
                : f.keys.nsec,
          );
          final background = entry == 'background';
          if (succeeds || background) {
            final operation = auth.headers(config, background: background);
            await expectLater(operation, completes);
            final headers = await operation;
            expect(
              headers,
              background ? isEmpty : contains('Nostr-Federated-Identity'),
              reason: entry,
            );
          } else {
            await expectLater(
              auth.headers(config),
              throwsA(
                entry == 'unavailable' || entry == 'current throttled'
                    ? AccountFailure.unavailable
                    : AccountFailure.denied,
              ),
              reason: entry,
            );
          }
          expect(
            signals,
            entry == 'refused' ||
                    entry == 'no receipt' ||
                    entry == 'same-session refresh denied'
                ? [(subject: 'owner', pubkey: f.keys.public)]
                : isEmpty,
            reason: entry,
          );
          expect(
            f.count('/identity/assertions'),
            const {
                  'no receipt',
                  'different key',
                  'different binding',
                  'current denied',
                  'current throttled',
                  'background',
                }.contains(entry)
                ? 0
                : 1,
            reason: entry,
          );
          expect(f.count('/current'), 1, reason: entry);
          if (succeeds) expect(f.bound, f.keys.public);
          if (refreshing) {
            await refreshed;
            await heldRead;
            expect(identical(originalSession, f.account.account), isFalse);
            expect(f.account.sessionChanges.value, epoch);
          }
          if (entry == 'same-session refresh') {
            expect(auth.failure, isNull);
            await auth.headers(config);
            expect(
              f.count('/identity/assertions'),
              1,
              reason: 'cache is attributed to the refreshed same session',
            );
          }
          expect(
            f.count('/repair-eligibility'),
            0,
            reason: 'auth only signals; the flow owns the advisory probe',
          );
          expect(f.boundaryFailures, isEmpty);
        } finally {
          if (readGate != null && !readGate.isCompleted) readGate.complete();
          await heldRead;
          auth.dispose();
          await f.dispose();
        }
      }
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets('verify refusal survives every advisory eligibility failure', (
    tester,
  ) async {
    for (final reason in ['pubkey_retired', 'pubkey_already_bound']) {
      for (final fault in ['503', '403', '409', 'unexpected', 'timeout']) {
        final f = _Fixture();
        await f.initialize();
        final semantics = tester.ensureSemantics();
        try {
          f.plainVerifyHttp = 409;
          f.plainVerifyCode = reason;
          f.eligibilityStatus = int.tryParse(fault) ?? 200;
          if (fault == 'unexpected') f.eligibilityState = 'unavailable';
          if (fault == 'timeout') {
            f.beforeEligibility = () async => throw TimeoutException('probe');
          }
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: HostedConnectSheet(
                  flow: f.flow,
                  fullScreen: fault != '503',
                ),
              ),
            ),
          );
          await f.flow.signInAccount();
          await tester.pumpAndSettle();
          expect(
            f.flow.problem,
            reason == 'pubkey_retired'
                ? HostedFlowProblem.identityRefused
                : HostedFlowProblem.identityAlreadyBound,
            reason: '$reason / $fault',
          );
          expect(find.text('Choose a different identity'), findsOneWidget);
          expect(f.flow.canChooseDifferentIdentity, isTrue);
          expect(f.flow.canRepairIdentity, isFalse);
          expect(f.account.lastRejectedRequest?.reason, reason);
          final message = hostedFlowProblemMessage(f.flow.problem);
          expect(
            tester.getSemantics(find.text(message)),
            matchesSemantics(
              label: fault == '503'
                  ? message
                  : 'Let’s try that again\n$message',
              isLiveRegion: true,
              isHeader: fault != '503',
              namesRoute: fault != '503',
            ),
          );
          expect(
            await f.store.refusedKeys(),
            reason == 'pubkey_retired' ? contains(f.keys.public) : isEmpty,
          );
          expect((await f.store.read())!.pubkey, f.keys.public);
        } finally {
          semantics.dispose();
          await tester.pumpWidget(const SizedBox.shrink());
          await f.dispose();
        }
      }
    }
  });

  testWidgets(
    'repair recheck expiry and switching preserve refusal provenance',
    (tester) async {
      for (final reason in ['pubkey_retired', 'pubkey_already_bound']) {
        for (final entry in [
          'expired start',
          'expired wait',
          'confirmation',
          'waiting',
        ]) {
          final f = _Fixture();
          await f.initialize();
          try {
            f.plainVerifyHttp = 409;
            f.plainVerifyCode = reason;
            f.eligibilityStatus = entry == 'expired wait' || entry == 'waiting'
                ? 429
                : 200;
            await f.flow.signInAccount();
            expect(await f.store.refusedKeys(), isEmpty);
            if (entry == 'expired wait') {
              f.eligibilityStatus = 404;
              await f.flow.repairIdentity();
              expect(
                f.flow.problem,
                reason == 'pubkey_retired'
                    ? HostedFlowProblem.identityRefused
                    : HostedFlowProblem.identityAlreadyBound,
              );
              expect(f.flow.canChooseDifferentIdentity, isTrue);
            } else if (entry == 'expired start') {
              f.startHttp = 404;
              await f.flow.repairIdentity();
              expect(
                f.flow.problem,
                reason == 'pubkey_retired'
                    ? HostedFlowProblem.identityRefused
                    : HostedFlowProblem.identityAlreadyBound,
              );
              expect(f.flow.canChooseDifferentIdentity, isTrue);
            }
            if (entry == 'expired wait') {
              // A remembered advisory 404 must never suppress verify-409 entry.
              f.eligibilityStatus = 200;
              await f.flow.signInAccount();
              expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            }
            final alternate = nostr.Keys('3'.padLeft(64, '0'));
            await const FlutterSecureStorage().write(
              key: 'buzz_communities',
              value: jsonEncode([
                {
                  'name': 'Other community',
                  'pubkey': alternate.public,
                  'nsec': alternate.nsec,
                },
              ]),
            );
            await f.flow.chooseDifferentIdentity();
            if (reason == 'pubkey_already_bound') {
              expect(await f.store.refusedKeys(), isEmpty);
              expect((await f.store.read())!.pubkey, f.keys.public);
              expect(f.flow.canChooseDifferentIdentity, isTrue);
            } else {
              expect(await f.store.refusedKeys(), contains(f.keys.public));
              expect(await f.store.read(), isNull);
            }
          } finally {
            await f.dispose();
          }
        }
      }
    },
  );

  testWidgets(
    'add-community repair restores intent and carries backup consent',
    (tester) async {
      const hpke = MethodChannel('buzz/hosted_hpke');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            hpke,
            (call) async => {
              'enc': Uint8List.fromList([4, ...List.filled(64, 1)]),
              'ciphertext': Uint8List(48),
            },
          );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(hpke, null),
      );
      for (final backedUp in [true, false]) {
        for (final cold in [false, true]) {
          final f = _Fixture();
          await f.initialize(backedUp: backedUp);
          try {
            f.eligibilityStatus = 200;
            final target = AddCommunityDeepLink(
              relayUrl: 'wss://team.${HostedEnvironment.communitySuffix}',
              name: 'Example community',
            );
            await f.flow.start(target);
            if (!backedUp) {
              expect(f.flow.stage, HostedFlowStage.confirmBackup);
              await f.flow.confirmBackup!();
            }
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            await f.flow.repairIdentity();
            expect(f.count('/repair-eligibility'), 1);
            expect(f.count('/actions/start'), 1);
            expect(f.count('/actions/status'), 0);
            if (cold) {
              await f.restart();
              expect(f.flow.stage, HostedFlowStage.signIn);
            }
            await f.returnFromLogin(tester);
            if (!backedUp) {
              expect(f.flow.stage, HostedFlowStage.confirmBackup);
              expect(f.count('/actions/status'), 0);
              await f.flow.confirmBackup!();
            }
            expect(
              f.flow.stage,
              HostedFlowStage.complete,
              reason: 'backedUp=$backedUp cold=$cold problem=${f.flow.problem}',
            );
            expect(f.repairedVerifications, 1);
            expect(f.entered.single.relayUrl, target.relayUrl);
            expect(
              (f.entered.single as AddCommunityDeepLink).name,
              target.name,
            );
            expect((await f.store.read())!.pubkey, f.keys.public);
            expect(
              (await f.store.read())!.hasBackupFor(
                backend: HostedEnvironment.origin.origin,
                subject: 'owner',
              ),
              isTrue,
            );
            expect(await f.store.refusedKeys(), isEmpty);
            final repairRequests = f.requests
                .where(
                  (r) =>
                      r.path.contains('/nostr-identities/') &&
                      !r.path.endsWith('/current'),
                )
                .map((r) => r.path.split('/').last)
                .toList();
            // There is one ordinary challenge/verify before repair is offered.
            expect(repairRequests, [
              'challenge',
              'verify',
              'repair-eligibility',
              'start',
              'status',
              'challenge',
              'verify',
            ]);
            expect(f.count('/actions/status'), 1);
            expect(
              f.requests.lastWhere((r) => r.path.endsWith('/verify')).body.keys,
              unorderedEquals(['challenge_id', 'nonce', 'signed_payload']),
            );
            expect(f.boundaryFailures, isEmpty);
          } finally {
            await f.dispose();
          }
        }
      }
    },
  );

  testWidgets('action-required outside repair leaves an ordinary retry', (
    tester,
  ) async {
    final f = _Fixture();
    await f.initialize();
    addTearDown(f.dispose);
    f.bound = f.keys.public;
    f.flow.dispose();
    f.flow = HostedFlow(
      account: f.account,
      browser: f.browser,
      store: f.store,
      identity: HostedIdentityService(account: f.account, store: f.store),
      enterCommunity: (_, _, _, _) async =>
          throw AccountFailure.identityActionRequired,
    );
    await f.flow.initialize();
    await f.flow.start(
      AddCommunityDeepLink(
        relayUrl: 'wss://team.${HostedEnvironment.communitySuffix}',
        name: 'Example',
      ),
    );
    expect(f.flow.problem, HostedFlowProblem.retry);
    expect(f.flow.canRetry, isTrue);
    expect(f.flow.canRepairIdentity, isFalse);
  });

  testWidgets('a superseded verify eligibility result still ends the flow', (
    tester,
  ) async {
    for (final change in [
      'session cleared',
      're-authenticated',
      'offer revision',
      'same-key bind',
      'active relay changed',
    ]) {
      final f = _Fixture();
      await f.initialize();
      try {
        f.plainVerifyHttp = 409;
        f.plainVerifyCode = 'pubkey_retired';
        f.eligibilityStatus = 200;
        f.beforeEligibility = () async {
          if (change == 'session cleared') {
            await f.account.clearLocalSession();
          } else if (change == 're-authenticated') {
            await f.account.exchange(code: 'fresh-login', verifier: 'v' * 43);
          } else if (change == 'offer revision') {
            f.flow.retryRepairOffers();
          } else if (change == 'same-key bind') {
            f.bound = f.keys.public;
            f.flow.identityBound('owner', f.keys.public);
          } else {
            f.activeRelay =
                'https://other.${HostedEnvironment.communitySuffix}';
          }
        };
        final pending = f.flow.signInAccount();
        await tester.pumpAndSettle();
        await pending;
        expect(f.flow.stage, HostedFlowStage.blocked, reason: change);
        expect(
          await f.store.refusedKeys(),
          isEmpty,
          reason: 'superseded proof cannot record refusal: $change',
        );
        expect(
          f.flow.problem,
          change == 'active relay changed'
              ? HostedFlowProblem.repairConfirmation
              : change == 'session cleared' || change == 're-authenticated'
              ? HostedFlowProblem.differentAccount
              : HostedFlowProblem.requestRejected,
          reason: change,
        );
      } finally {
        await f.dispose();
      }
    }
  }, skip: !HostedEnvironment.enabled);

  testWidgets('Check again keeps retry after a transient eligibility failure', (
    tester,
  ) async {
    for (final entry in ['reconnect', 'verify 409']) {
      for (final outcome in [
        '503',
        '403',
        '409',
        '422',
        'timeout',
        'transport',
        'unexpected',
        'session cleared',
        're-authenticated',
        'offer revision',
        'same-key bind',
        'active relay changed',
      ]) {
        final f = _Fixture();
        await f.initialize();
        HostedRelayAuth? auth;
        try {
          if (entry == 'reconnect') {
            await f.flow.reconnectAccount();
            await f.returnFromLogin(tester, repair: false);
            auth = HostedRelayAuth(
              f.account,
              enabled: true,
              discover: (_) async => true,
              onUnboundSavedIdentity: (subject, pubkey, relay) => unawaited(
                f.flow.offerReconnectRepair(subject, pubkey, relay),
              ),
            );
            await expectLater(
              auth.headers(
                RelayConfig(baseUrl: f.activeRelay, nsec: f.keys.nsec),
              ),
              throwsA(AccountFailure.denied),
            );
          } else {
            f.plainVerifyHttp = 409;
            f.plainVerifyCode = 'pubkey_retired';
            await f.flow.signInAccount();
          }
          await tester.pumpAndSettle();
          expect(
            f.flow.problem,
            HostedFlowProblem.repairWaiting,
            reason: entry,
          );
          f.eligibilityStatus = int.tryParse(outcome) ?? 200;
          if (outcome == 'unexpected') f.eligibilityState = 'unavailable';
          f.beforeEligibility = () async {
            if (outcome == 'timeout') throw TimeoutException('probe');
            if (outcome == 'transport') throw http.ClientException('probe');
            if (outcome == 'session cleared') {
              await f.account.clearLocalSession();
            }
            if (outcome == 're-authenticated') {
              await f.account.exchange(code: 'fresh-login', verifier: 'v' * 43);
            }
            if (outcome == 'offer revision') f.flow.retryRepairOffers();
            if (outcome == 'same-key bind') {
              f.bound = f.keys.public;
              f.flow.identityBound('owner', f.keys.public);
            }
            if (outcome == 'active relay changed') {
              f.activeRelay =
                  'https://other.${HostedEnvironment.communitySuffix}';
            }
          };
          final check = f.flow.repairIdentity();
          await tester.pumpAndSettle();
          await check;
          expect(
            f.flow.stage,
            HostedFlowStage.blocked,
            reason: '$entry / $outcome',
          );
          expect(
            await f.store.refusedKeys(),
            isEmpty,
            reason: '$entry / $outcome',
          );
          expect(
            f.flow.problem,
            outcome == 'active relay changed'
                ? HostedFlowProblem.repairConfirmation
                : HostedFlowProblem.retry,
            reason: '$entry / $outcome',
          );
          if (const {
            '503',
            '403',
            '409',
            '422',
            'timeout',
            'transport',
            'unexpected',
          }.contains(outcome)) {
            final logins = f.logins.length;
            f.beforeEligibility = null;
            f.eligibilityStatus = 200;
            f.eligibilityState = 'eligible';
            final retry = f.flow.retry();
            await tester.pumpAndSettle();
            await retry;
            expect(
              f.logins,
              hasLength(logins),
              reason: 'transient repair Retry is not a new account login',
            );
            expect(
              f.flow.problem,
              HostedFlowProblem.repairConfirmation,
              reason: '$entry / $outcome',
            );
            expect(f.flow.canRepairIdentity, isTrue);
            expect(await f.store.refusedKeys(), isEmpty);
          }
        } finally {
          auth?.dispose();
          await f.dispose();
        }
      }
    }
  }, skip: !HostedEnvironment.enabled);

  testWidgets('an automatic offer survives a passive restore already running', (
    tester,
  ) async {
    for (final change in [
      'none',
      'relay changed while queued',
      'session cleared while queued',
    ]) {
      final f = _Fixture();
      await f.initialize();
      HostedRelayAuth? auth;
      final restoreHeld = Completer<void>();
      final restoreStarted = Completer<void>();
      final eligibilityHeld = Completer<void>();
      final eligibilityStarted = Completer<void>();
      try {
        await f.flow.reconnectAccount();
        await f.returnFromLogin(tester, repair: false);
        await f.flow.leave();
        await tester.pumpAndSettle();
        f.eligibilityStatus = 200;
        f.beforeEligibility = () async {
          eligibilityStarted.complete();
          await eligibilityHeld.future;
        };
        auth = HostedRelayAuth(
          f.account,
          enabled: true,
          discover: (_) async => true,
          onUnboundSavedIdentity: (subject, pubkey, relay) =>
              unawaited(f.flow.offerReconnectRepair(subject, pubkey, relay)),
        );
        final denied = auth
            .headers(RelayConfig(baseUrl: f.activeRelay, nsec: f.keys.nsec))
            .then<void>((_) {}, onError: (Object _) {});
        for (var i = 0; i < 6 && !eligibilityStarted.isCompleted; i++) {
          await tester.pump();
        }
        expect(eligibilityStarted.isCompleted, isTrue);
        f.beforeMe = () async {
          if (!restoreStarted.isCompleted) restoreStarted.complete();
          await restoreHeld.future;
        };
        // Mounting account entry restores without opening a browser.
        final passive = f.flow.signInAccount(openBrowser: false);
        for (var i = 0; i < 6 && !restoreStarted.isCompleted; i++) {
          await tester.pump();
        }
        expect(restoreStarted.isCompleted, isTrue);
        eligibilityHeld.complete();
        await tester.pump();
        await tester.pump();
        if (change == 'relay changed while queued') {
          f.activeRelay = 'https://other.${HostedEnvironment.communitySuffix}';
        }
        if (change == 'session cleared while queued') {
          await f.account.clearLocalSession();
        }
        restoreHeld.complete();
        await passive;
        await denied;
        await tester.pumpAndSettle();
        expect(
          f.flow.stage,
          change == 'none' ? HostedFlowStage.blocked : HostedFlowStage.idle,
          reason: change,
        );
        expect(
          f.flow.problem,
          change == 'none' ? HostedFlowProblem.repairConfirmation : isNull,
          reason: change,
        );
        expect(f.flow.canRepairIdentity, change == 'none', reason: change);
      } finally {
        if (!restoreHeld.isCompleted) restoreHeld.complete();
        if (!eligibilityHeld.isCompleted) eligibilityHeld.complete();
        auth?.dispose();
        await f.dispose();
      }
    }
  }, skip: !HostedEnvironment.enabled);
}

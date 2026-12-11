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
            f.bound = null;
            f.denyAssertion = true;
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

            await refused();
            // No callback is hand-wired here: createHostedFlow must install it.
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
            await f.flow.leave();
            await f.settle(tester);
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
          } finally {
            await f.dispose(tester);
          }
        }, f.client),
      );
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
      ]) {
        final f = _Fixture();
        await f.initialize(backedUp: entry != 'no receipt');
        final signals = <({String subject, String pubkey})>[];
        final organization = entry == 'organization';
        final auth = HostedRelayAuth(
          f.account,
          enabled: true,
          organization: organization ? f.account : null,
          organizationRelay: (_) => organization,
          discover: (_) async => true,
          onUnboundSavedIdentity: (subject, pubkey) =>
              signals.add((subject: subject, pubkey: pubkey)),
        );
        try {
          f.assertionHttp = entry == 'unavailable'
              ? 503
              : entry == 'legacy' || organization
              ? 200
              : 403;
          if (entry == 'different binding') f.bound = '0' * 64;
          if (entry == 'current denied') f.currentHttp = 403;
          if (entry == 'current throttled') f.currentHttp = 429;
          if (entry == 'changed session') {
            f.beforeAssertion = f.account.clearLocalSession;
          }
          final config = RelayConfig(
            baseUrl: 'https://team.${HostedEnvironment.communitySuffix}',
            nsec: entry == 'different key'
                ? nostr.Keys('2'.padLeft(64, '0')).nsec
                : f.keys.nsec,
          );
          final background = entry == 'background';
          if (entry == 'legacy' || organization || background) {
            final headers = await auth.headers(config, background: background);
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
            entry == 'refused' || entry == 'no receipt'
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
          if (entry == 'legacy' || organization) expect(f.bound, f.keys.public);
          expect(
            f.count('/repair-eligibility'),
            0,
            reason: 'auth only signals; the flow owns the advisory probe',
          );
          expect(f.boundaryFailures, isEmpty);
        } finally {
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
}

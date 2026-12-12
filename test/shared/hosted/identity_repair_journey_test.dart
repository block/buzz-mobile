import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:buzz/shared/channels/channel_list_snapshot.dart';

import 'package:buzz/shared/deeplink/deep_link.dart';
import 'package:buzz/features/channels/channels_page.dart';

import 'package:buzz/features/onboarding/hosted_connect_page.dart';
import 'package:buzz/features/onboarding/hosted_connect_sheet.dart';
import 'package:buzz/features/onboarding/hosted_reconnect_banner.dart';
import 'package:buzz/shared/widgets/onboarding_route.dart';
import 'package:buzz/shared/widgets/onboarding_step_page.dart';
import 'package:buzz/shared/hosted/account_identity_store.dart';
import 'package:buzz/shared/hosted/browser_auth.dart';
import 'package:buzz/shared/hosted/builderlab_account.dart';
import 'package:buzz/shared/hosted/hosted_environment.dart';
import 'package:buzz/shared/hosted/hosted_community_connection.dart';
import 'package:buzz/shared/hosted/hosted_flow.dart';
import 'package:buzz/shared/hosted/hosted_flow_problem_message.dart';
import 'package:buzz/shared/hosted/hosted_identity_service.dart';
import 'package:buzz/shared/hosted/hosted_relay_auth.dart';
import 'package:buzz/shared/relay/relay_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nostr/nostr.dart' as nostr;
import '../../helpers/test_assertion.dart';
import '../../helpers/hosted_journey_fixture.dart';
import 'package:buzz/shared/community/community.dart';
import 'package:buzz/shared/community/community_provider.dart';

part 'identity_repair_regressions.dart';
part 'identity_repair_community_regressions.dart';
part 'identity_repair_navigation_regressions.dart';

// Replace only the OS link subscription; the real browser state/PKCE handler,
// account client, signing, secure-store owner and flow all run in this journey.
class _Browser extends BrowserAuth {
  _Browser({super.openBrowser});
  @override
  Future<void> initialize() async {}
}

class _RelayConfig extends RelayConfigNotifier {
  _RelayConfig(this.config);
  final RelayConfig config;
  @override
  RelayConfig build() => config;
}

class _Fixture {
  final keys = nostr.Keys('1'.padLeft(64, '0'));
  final store = AccountIdentityStore(subject: 'owner');
  static const actionId = '12345678-1234-1234-1234-123456789012';
  late final BuilderlabAccountClient account;
  late _Browser browser;
  late HostedFlow flow;
  final entered = <BuzzDeepLink>[];
  final requests = <({String path, Map<String, dynamic> body})>[];
  Uri? login;
  String? bound;
  String activeRelay = 'https://team.${HostedEnvironment.communitySuffix}';
  Future<void> Function()? beforeCurrent;
  Future<void> Function()? beforeMe;
  int eligibilityStatus = 429;
  String retryCode = 'identity_repair_cooldown';
  int retrySeconds = 30;
  int startHttp = 200;
  bool expireRepair = false;
  String actionState = 'verified';
  int statusHttp = 200;
  int currentHttp = 200;
  int assertionHttp = 403;
  Future<void> Function()? beforeAssertion;
  int listHttp = 200;
  int plainVerifyHttp = 403;
  String plainVerifyCode = 'unauthorized';
  String eligibilityState = 'eligible';
  Map<String, dynamic> startOverrides = {};
  Map<String, dynamic> statusOverrides = {};
  Future<void> Function()? beforeEligibility;
  Future<void> Function()? beforeList;
  List<Map<String, dynamic>> knownCommunities = [];
  Future<void> Function()? beforeStart;
  Future<void> Function()? beforeStatus;
  String? replacementBackupKey;
  final logins = <Uri>[];
  bool repairChallenge = false;
  int repairedVerifications = 0;
  final boundaryFailures = <Object>[];

  Future<void> initialize({bool backedUp = true}) async {
    FlutterSecureStorage.setMockInitialValues({});
    final expiry = DateTime.now()
        .toUtc()
        .add(const Duration(hours: 1))
        .toIso8601String();
    account = BuilderlabAccountClient(
      httpClient: MockClient((request) async {
        try {
          final path = request.url.path;
          final body = request.body.isEmpty
              ? <String, dynamic>{}
              : jsonDecode(request.body) as Map<String, dynamic>;
          requests.add((path: path, body: body));
          http.Response response(
            Map<String, dynamic> data, [
            int status = 200,
          ]) => http.Response(jsonEncode(data), status);
          if (path.endsWith('/exchange')) {
            return response({
              'session_credential': 'session',
              'expires_at': expiry,
            });
          }
          if (path.endsWith('/me')) {
            await beforeMe?.call();
            return response({
              'subject': 'owner',
              'email': 'owner@example.org',
              'expires_at': expiry,
            });
          }
          expectSync(
            request.headers['Origin'],
            account.accountOrigin.toString(),
          );
          if (path.endsWith('/current')) {
            await beforeCurrent?.call();
            if (currentHttp != 200) return response({}, currentHttp);
            return response({
              'identity': bound == null ? null : {'pubkey_hex': bound},
            });
          }
          if (path.endsWith('/identity/assertions')) {
            await beforeAssertion?.call();
            if (assertionHttp != 200) return response({}, assertionHttp);
            bound = keys.public;
            return response({
              'assertion': testAssertion('saved-key'),
              'nostr_pubkey': keys.public,
              'expires_at': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 120,
            });
          }
          if (path.endsWith('/nsec-backups/enrollment')) {
            return response({
              'version': 1,
              'suite': {'kem_id': 16, 'kdf_id': 1, 'aead_id': 2},
              'recipient_key_id': 'example-key',
              'service_namespace': 'backup/example',
              'owner_id': 'owner',
              'backup_id': actionId,
              'nostr_pubkey': keys.public,
              'recipient_public_key': base64UrlEncode([
                4,
                ...List.filled(64, 1),
              ]).replaceAll('=', ''),
            });
          }
          if (path.endsWith('/nsec-backups')) {
            return response({'stored': true, 'backup_id': body['backup_id']});
          }
          if (path.endsWith('/known-communities/add')) return response({});
          if (path.endsWith('/nsec-backups/status')) {
            return response({
              'backup_nostr_pubkeys': [replacementBackupKey ?? keys.public],
              'current_nostr_pubkey': bound,
            });
          }
          if (path.endsWith('/repair-eligibility')) {
            await beforeEligibility?.call();
            expectSync(body, {'pubkey_hex': keys.public});
            if (eligibilityStatus == 429) {
              return http.Response(
                jsonEncode({
                  'error': {'code': retryCode},
                }),
                429,
                headers: {'retry-after': '$retrySeconds'},
              );
            }
            if (eligibilityStatus == 404) {
              return response({
                'error': {'code': 'identity_action_unavailable'},
              }, 404);
            }
            if (eligibilityStatus != 200) {
              return response({}, eligibilityStatus);
            }
            return response({
              'state': eligibilityState,
              'pubkey_hex': keys.public,
            });
          }
          if (path.endsWith('/actions/start') ||
              path.endsWith('/actions/status')) {
            if (path.endsWith('/start')) {
              await beforeStart?.call();
              if (startHttp == 429) {
                return http.Response(
                  jsonEncode({
                    'error': {'code': retryCode},
                  }),
                  429,
                  headers: {'retry-after': '$retrySeconds'},
                );
              }
              if (startHttp != 200) return response({}, startHttp);
              expectSync(body, {
                'purpose': 'REPAIR',
                'pubkey_hex': keys.public,
              });
            } else {
              await beforeStatus?.call();
              expectSync(body, {'action_id': actionId});
              if (statusHttp != 200) return response({}, statusHttp);
            }
            return response({
              'action_id': actionId,
              'purpose': 'REPAIR',
              'pubkey_hex': keys.public,
              'state': path.endsWith('/start') ? 'login_required' : actionState,
              'login_path': '/api/goose/v1/auth/login',
              ...path.endsWith('/start') ? startOverrides : statusOverrides,
            });
          }
          if (path.endsWith('/challenge')) {
            repairChallenge = body['nostr_identity_action_id'] == actionId;
            return response({
              'challenge_id': actionId,
              'nonce': 'a' * 43,
              'verification_code': '123456',
              'origin': HostedEnvironment.origin.toString(),
              'expires_at': '2099-01-01T00:00:00Z',
            });
          }
          if (path.endsWith('/verify')) {
            expectSync(
              body.keys,
              unorderedEquals(['challenge_id', 'nonce', 'signed_payload']),
            );
            if (!repairChallenge) {
              return response({
                'error': {'code': plainVerifyCode},
              }, plainVerifyHttp);
            }
            if (expireRepair) {
              return response({
                'error': {'code': 'identity_action_required'},
              }, 428);
            }
            final signed = jsonDecode(body['signed_payload'] as String) as Map;
            expectSync(signed['pubkey'], keys.public);
            expectSync(signed['kind'], 24243);
            expectSync(
              signed['tags'],
              contains(equals(['challenge_id', actionId])),
            );
            expectSync(
              signed['sig'],
              isA<String>().having((s) => s.length, 'length', 128),
            );
            repairedVerifications++;
            bound = keys.public;
            return response({
              'identity': {'pubkey_hex': bound},
            });
          }
          if (path.endsWith('/known-communities/list')) {
            await beforeList?.call();
            return response({'communities': knownCommunities}, listHttp);
          }
          fail('Unexpected route $path');
        } catch (error) {
          boundaryFailures.add(error);
          rethrow;
        }
      }),
    );
    browser = newBrowser();
    await account.exchange(code: 'initial-code', verifier: 'v' * 43);
    await store.create(keys.nsec);
    if (backedUp) {
      await store.confirmBackup(
        BackupReceipt(
          backend: HostedEnvironment.origin.origin,
          subject: 'owner',
          pubkey: keys.public,
          backupId: 'backup',
        ),
      );
    }
    flow = newFlow();
    await flow.initialize();
  }

  _Browser newBrowser() => _Browser(
    openBrowser: (uri) async {
      login = uri;
      logins.add(uri);
      return null;
    },
  );

  HostedFlow newFlow() => HostedFlow(
    account: account,
    browser: browser,
    store: store,
    activeRelay: () => activeRelay,
    identity: HostedIdentityService(account: account, store: store),
    enterCommunity: (link, _, _, current) async {
      expectSync(current(), isTrue);
      entered.add(link);
    },
  );

  Future<void> restart() async {
    flow.dispose();
    await browser.dispose();
    browser = newBrowser();
    flow = newFlow();
    await flow.initialize();
  }

  Future<void> returnFromLogin(
    WidgetTester tester, {
    bool repair = true,
  }) async {
    final uri = login!;
    if (repair) {
      expect(uri.path, '/api/goose/v1/auth/login');
      expect(uri.queryParameters['type'], 'cli');
      expect(uri.queryParameters['nostr_identity_action_id'], actionId);
    }
    expect(uri.queryParameters['code_challenge_method'], 'S256');
    expect(uri.queryParameters['code_challenge']!.length, 43);
    await browser.receive(
      Uri.parse(BrowserAuth.callback).replace(
        queryParameters: {
          'state': uri.queryParameters['state']!,
          'code': 'repair-code',
        },
      ),
    );
    try {
      await tester.pumpAndSettle();
    } catch (error) {
      fail(
        'Callback did not settle: stage=${flow.stage}, problem=${flow.problem}, '
        'bound=$bound, boundaryFailures=$boundaryFailures, '
        'lastRequests=${requests.skip(requests.length > 8 ? requests.length - 8 : 0).map((r) => r.path).toList()}: $error',
      );
    }
    expect(boundaryFailures, isEmpty);
  }

  int count(String suffix) =>
      requests.where((r) => r.path.endsWith(suffix)).length;

  Future<void> swapSavedKey() async {
    final replacement = nostr.Keys('2'.padLeft(64, '0'));
    await const FlutterSecureStorage().delete(
      key:
          '${AccountIdentityStore.storageKey}_subject_${base64Url.encode(utf8.encode('owner'))}',
    );
    await store.create(replacement.nsec);
    await store.confirmBackup(
      BackupReceipt(
        backend: HostedEnvironment.origin.origin,
        subject: 'owner',
        pubkey: replacement.public,
        backupId: 'replacement-backup',
      ),
    );
    replacementBackupKey = replacement.public;
  }

  Future<void> dispose() async {
    flow.dispose();
    await browser.dispose();
    account.dispose();
  }
}

void main() {
  repairRegressionJourneys();
  repairCommunityRegressionJourneys();
  repairNavigationRegressionJourneys();
  test('repair wait durations round up in readable units', () {
    for (final (seconds, expected) in [
      (1, '1 second'),
      (30, '30 seconds'),
      (60, '1 minute'),
      (61, '2 minutes'),
      (3600, '1 hour'),
      (3601, '2 hours'),
    ]) {
      expect(hostedRepairWaitMessage(seconds), 'Try again in $expected.');
    }
  });
  const browserChannel = MethodChannel('buzz/browser_auth');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(browserChannel, (_) async => null);
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(browserChannel, null);
  });
  testWidgets(
    'reconnect detects an unpaired saved key and repairs without discovery',
    (tester) async {
      final f = _Fixture();
      await f.initialize();
      addTearDown(f.dispose);
      f.eligibilityStatus = 200;
      final currentBefore = f.count('/current');
      final eligibilityBefore = f.count('/repair-eligibility');
      await f.flow.reconnectAccount();
      await f.returnFromLogin(tester, repair: false);
      expect(f.flow.stage, HostedFlowStage.complete);
      expect(f.count('/current'), currentBefore);
      expect(f.count('/repair-eligibility'), eligibilityBefore);
      final auth = HostedRelayAuth(
        f.account,
        enabled: true,
        discover: (_) async => true,
        onUnboundSavedIdentity: (subject, pubkey, relay) {
          unawaited(f.flow.offerReconnectRepair(subject, pubkey, relay));
        },
      );
      addTearDown(auth.dispose);
      final config = RelayConfig(
        baseUrl: 'https://team.${HostedEnvironment.communitySuffix}',
        nsec: f.keys.nsec,
      );
      await expectLater(auth.headers(config), throwsA(AccountFailure.denied));
      await tester.pumpAndSettle();
      expect(f.count('/current'), currentBefore + 1);
      expect(f.count('/repair-eligibility'), eligibilityBefore + 1);
      expect(auth.failure, AccountFailure.denied);
      expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
      // Declining the advisory offer must leave relay recovery reachable.
      await f.flow.leave();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            hostedRelayAuthProvider.overrideWithValue(auth),
            relayConfigProvider.overrideWith(() => _RelayConfig(config)),
          ],
          child: MaterialApp(
            home: Scaffold(body: HostedReconnectBanner(flow: f.flow)),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Use a different account'), findsOneWidget);
      expect((await f.store.read())!.pubkey, f.keys.public);
      await tester.pumpWidget(const SizedBox.shrink());
      final probesAfterDecline = f.count('/repair-eligibility');
      await expectLater(auth.headers(config), throwsA(AccountFailure.denied));
      await tester.pumpAndSettle();
      expect(f.flow.stage, HostedFlowStage.idle);
      expect(f.count('/repair-eligibility'), probesAfterDecline);
      f.flow.retryRepairOffers();
      await expectLater(auth.headers(config), throwsA(AccountFailure.denied));
      await tester.pumpAndSettle();
      expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
      await f.flow.repairIdentity();
      await f.returnFromLogin(tester);
      expect(f.flow.stage, HostedFlowStage.complete);
      expect(f.bound, f.keys.public);
      expect(
        f.requests.any((r) => r.path.endsWith('/known-communities/list')),
        isFalse,
      );
      expect(await f.store.refusedKeys(), isEmpty);
    },
    skip: !HostedEnvironment.enabled,
  );

  testWidgets('unverified or other-session actions cannot reach signing', (
    tester,
  ) async {
    for (final row in [
      for (final state in [
        'login_required',
        'verified_other_session',
        'expired',
        'invalidated',
        'completed',
      ])
        (label: state, patch: <String, dynamic>{'state': state}, http: 200),
      (
        label: 'wrong purpose',
        patch: <String, dynamic>{'purpose': 'PERMANENT_RETIRE'},
        http: 200,
      ),
      (
        label: 'wrong key',
        patch: <String, dynamic>{'pubkey_hex': '0' * 64},
        http: 200,
      ),
      (
        label: 'wrong action',
        patch: <String, dynamic>{
          'action_id': '22345678-1234-1234-1234-123456789012',
        },
        http: 200,
      ),
      (label: 'missing action', patch: <String, dynamic>{}, http: 404),
    ]) {
      final f = _Fixture();
      await f.initialize();
      try {
        f.eligibilityStatus = 200;
        await f.flow.signInAccount();
        await f.flow.repairIdentity();
        f.statusOverrides = row.patch;
        f.statusHttp = row.http;
        final before = f.requests
            .where((r) => r.path.endsWith('/challenge'))
            .length;
        await f.returnFromLogin(tester);
        expect(
          f.flow.problem,
          HostedFlowProblem.repairRestart,
          reason: row.label,
        );
        expect(
          f.requests.where((r) => r.path.endsWith('/challenge')).length,
          before,
          reason: row.label,
        );
        expect(await f.store.refusedKeys(), isEmpty);
        expect((await f.store.read())!.pubkey, f.keys.public);
      } finally {
        await f.dispose();
      }
    }
  });
  testWidgets('reconnect probe failures preserve the completed sign-in', (
    tester,
  ) async {
    for (final failure in [
      'current unavailable',
      'eligibility unavailable',
      'unreadable store',
    ]) {
      final f = _Fixture();
      await f.initialize();
      try {
        f.eligibilityStatus = failure == 'eligibility unavailable' ? 503 : 200;
        f.currentHttp = failure == 'current unavailable' ? 503 : 200;
        await f.flow.reconnectAccount();
        final slot =
            '${AccountIdentityStore.storageKey}_subject_${base64Url.encode(utf8.encode('owner'))}';
        final original = await const FlutterSecureStorage().read(key: slot);
        if (failure == 'unreadable store') {
          await const FlutterSecureStorage().write(
            key: slot,
            value: 'unreadable',
          );
        }
        var observedReconnect = false;
        f.flow.addListener(() {
          if (f.flow.stage == HostedFlowStage.complete) {
            observedReconnect = f.flow.reconnecting;
          }
        });
        final currentBefore = f.count('/current');
        final eligibilityBefore = f.count('/repair-eligibility');
        await f.returnFromLogin(tester, repair: false);
        expect(f.count('/current'), currentBefore);
        expect(f.count('/repair-eligibility'), eligibilityBefore);
        expect(f.flow.stage, HostedFlowStage.complete, reason: failure);
        expect(observedReconnect, isTrue, reason: failure);
        expect(f.logins, hasLength(1));
        expect(f.count('/actions/start'), 0);
        await const FlutterSecureStorage().write(key: slot, value: original);
        expect((await f.store.read())!.pubkey, f.keys.public);
      } finally {
        await f.dispose();
      }
    }
  });

  testWidgets(
    'invalid eligibility and action-start tuples never open repair login',
    (tester) async {
      for (final row in [
        (
          label: 'ineligible',
          eligibility: 'unavailable',
          patch: <String, dynamic>{},
        ),
        (
          label: 'wrong key',
          eligibility: 'eligible',
          patch: <String, dynamic>{'pubkey_hex': '0' * 64},
        ),
        (
          label: 'wrong purpose',
          eligibility: 'eligible',
          patch: <String, dynamic>{'purpose': 'PERMANENT_RETIRE'},
        ),
        (
          label: 'wrong state',
          eligibility: 'eligible',
          patch: <String, dynamic>{'state': 'verified'},
        ),
        (
          label: 'invalid id',
          eligibility: 'eligible',
          patch: <String, dynamic>{'action_id': 'invalid'},
        ),
      ]) {
        final f = _Fixture();
        await f.initialize();
        try {
          f.eligibilityStatus = 200;
          f.eligibilityState = row.eligibility;
          f.startOverrides = row.patch;
          await f.flow.signInAccount();
          await f.flow.repairIdentity();
          expect(
            f.flow.problem,
            row.label == 'ineligible'
                ? HostedFlowProblem.denied
                : HostedFlowProblem.invalidResponse,
            reason: row.label,
          );
          expect(f.logins, isEmpty, reason: row.label);
          expect(await f.store.refusedKeys(), isEmpty);
        } finally {
          await f.dispose();
        }
      }
    },
  );

  testWidgets('repair rechecks the session and saved key across handoffs', (
    tester,
  ) async {
    for (final fault in [
      'cleared before tap',
      'cleared during start',
      'key before callback',
      'key after restore',
    ]) {
      final f = _Fixture();
      await f.initialize();
      try {
        f.eligibilityStatus = 200;
        await f.flow.signInAccount();
        if (fault == 'cleared before tap') {
          final calls = f.requests.length;
          await f.account.clearLocalSession();
          expect(f.flow.canRepairIdentity, isFalse);
          await f.flow.repairIdentity();
          expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
          expect(f.requests, hasLength(calls));
        } else if (fault == 'cleared during start') {
          f.beforeStart = f.account.clearLocalSession;
          await f.flow.repairIdentity();
          expect(f.flow.problem, HostedFlowProblem.differentAccount);
          expect(f.logins, isEmpty);
        } else {
          await f.flow.repairIdentity();
          final beforeChallenge = f.count('/challenge');
          final beforeVerify = f.count('/verify');
          if (fault == 'key before callback') {
            await f.swapSavedKey();
          } else {
            f.beforeStatus = () async {
              f.beforeStatus = null;
              await f.swapSavedKey();
            };
          }
          await f.returnFromLogin(tester);
          expect(
            f.flow.problem,
            HostedFlowProblem.identityMismatch,
            reason: fault,
          );
          expect(f.count('/challenge'), beforeChallenge, reason: fault);
          expect(f.count('/verify'), beforeVerify, reason: fault);
          if (fault == 'key before callback') {
            expect(f.count('/actions/status'), 0);
          }
        }
        expect(await f.store.refusedKeys(), isEmpty);
      } finally {
        await f.dispose();
      }
    }
  });

  testWidgets(
    'navigation drops repair authority and unrelated verify failures never probe',
    (tester) async {
      for (final entry in ['restart login', 'web bind', 'unrelated conflict']) {
        final f = _Fixture();
        await f.initialize();
        try {
          f.eligibilityStatus = 200;
          if (entry == 'restart login') {
            await f.flow.signInAccount();
            await f.flow.repairIdentity();
            expect(
              f.login!.queryParameters['nostr_identity_action_id'],
              _Fixture.actionId,
            );
            await f.flow.retry();
            expect(f.count('/actions/status'), 0);
            expect(f.flow.problem, HostedFlowProblem.repairConfirmation);
          } else if (entry == 'web bind') {
            final request = parseNostrBindDeepLink(
              Uri(
                scheme: 'buzz',
                host: 'nostr-bind',
                queryParameters: {
                  'challenge_id': _Fixture.actionId,
                  'nonce': 'a' * 43,
                  'verification_code': '123456',
                  'origin': HostedEnvironment.origin.toString(),
                  'expires_at': '2099-01-01T00:00:00Z',
                  'audience': 'buzz:nostr-identity',
                  'action': 'bind_nostr_identity',
                  'protocol': 'buzz-nostr-identity',
                  'version': '1',
                  'return': 'browser_fragment_v1',
                  'callback_url': HostedEnvironment.origin
                      .resolve('/buzz')
                      .toString(),
                },
              ),
            )!;
            await f.flow.start(request);
            expect(f.flow.problem, HostedFlowProblem.denied);
            expect(f.count('/repair-eligibility'), 0);
          } else {
            f.plainVerifyHttp = 409;
            f.plainVerifyCode = 'challenge_consumed';
            await f.flow.signInAccount();
            expect(f.flow.problem, HostedFlowProblem.requestRejected);
            expect(f.count('/repair-eligibility'), 0);
          }
          expect(await f.store.refusedKeys(), isEmpty);
        } finally {
          await f.dispose();
        }
      }
    },
  );

  testWidgets(
    'a non-paired key conflict keeps an explicit alternative to repair',
    (tester) async {
      for (final row in [
        (eligibility: 200, outcome: 'switch'),
        (eligibility: 429, outcome: 'switch'),
        (eligibility: 200, outcome: 'repair then list rejection'),
        (eligibility: 200, outcome: 'release unavailable'),
      ]) {
        final eligibility = row.eligibility;
        final f = _Fixture();
        await f.initialize();
        try {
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
          f.eligibilityStatus = eligibility;
          f.plainVerifyHttp = 409;
          f.plainVerifyCode = 'pubkey_retired';
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                home: Scaffold(
                  body: HostedConnectSheet(flow: f.flow, fullScreen: true),
                ),
              ),
            ),
          );
          await f.flow.signInAccount();
          await tester.pumpAndSettle();
          expect(
            find.text(
              eligibility == 200
                  ? 'Re-pair your identity'
                  : 'Waiting to re-pair',
            ),
            findsOneWidget,
          );
          expect(
            find.widgetWithText(TextButton, 'Choose a different identity'),
            findsOneWidget,
          );
          expect(
            find.widgetWithText(
              FilledButton,
              eligibility == 200 ? 'Re-pair identity' : 'Check again',
            ),
            findsOneWidget,
          );
          expect(await f.store.refusedKeys(), isEmpty);
          expect((await f.store.read())!.pubkey, f.keys.public);
          expect(f.logins, isEmpty);
          if (row.outcome == 'repair then list rejection') {
            f.listHttp = 400;
            await tester.tap(find.text('Re-pair identity'));
            await tester.pumpAndSettle();
            await f.returnFromLogin(tester);
            expect(f.bound, f.keys.public);
            expect(f.flow.problem, HostedFlowProblem.requestRejected);
            expect(f.flow.canChooseDifferentIdentity, isFalse);
            expect(find.text('Choose a different identity'), findsNothing);
            expect(await f.store.refusedKeys(), isEmpty);
            expect((await f.store.read())!.pubkey, f.keys.public);
          } else {
            if (row.outcome == 'release unavailable') {
              f.startHttp = 429;
              f.retryCode = 'too_many_attempts';
              f.retrySeconds = 3600;
              await tester.tap(find.text('Re-pair identity'));
              await tester.pumpAndSettle();
              // The old key's backup vanished before switching. The existing
              // preservation guard must keep the account slot and repair UI.
              f.replacementBackupKey = '0' * 64;
            }
            await tester.tap(find.text('Choose a different identity'));
            await tester.pumpAndSettle();
            if (row.outcome == 'release unavailable') {
              expect(f.flow.canRepairIdentity, isTrue);
              expect(f.flow.problem, HostedFlowProblem.repairWaiting);
              expect(find.text('Try again in 1 hour.'), findsOneWidget);
              expect(
                find.textContaining('Too many identity repair attempts.'),
                findsOneWidget,
              );
              expect((await f.store.read())!.pubkey, f.keys.public);
            } else {
              expect(f.flow.stage, HostedFlowStage.chooseIdentity);
              expect(
                f.flow.identityChoices.map((choice) => choice.pubkey),
                contains(alternate.public),
              );
              expect(await f.store.read(), isNull);
            }
            expect(await f.store.refusedKeys(), contains(f.keys.public));
            expect(f.logins, isEmpty);
          }
          expect(f.boundaryFailures, isEmpty);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          await f.dispose();
        }
      }
    },
  );

  testWidgets(
    're-pair journey waits, confirms, restarts an expired login and keeps the key',
    (tester) async {
      final f = _Fixture();
      await f.initialize();
      addTearDown(f.dispose);
      final semantics = tester.ensureSemantics();
      for (final announce in [false, true]) {
        await tester.pumpWidget(
          MaterialApp(
            home: OnboardingStepPage(
              key: ValueKey(announce),
              title: 'Example title',
              subtitle: 'Example message',
              announceStatus: announce,
              onBack: () {},
              content: const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (announce) {
          expect(
            tester.getSemantics(find.text('Example title')),
            matchesSemantics(
              label: 'Example title\nExample message',
              isHeader: true,
              namesRoute: true,
              isLiveRegion: true,
            ),
          );
          expect(
            tester.getSemantics(find.text('Example message')).id,
            tester.getSemantics(find.text('Example title')).id,
          );
        } else {
          expect(
            tester.getSemantics(find.text('Example title')),
            matchesSemantics(
              label: 'Example title',
              isHeader: true,
              namesRoute: true,
            ),
          );
          expect(
            tester.getSemantics(find.text('Example message')),
            matchesSemantics(label: 'Example message'),
          );
        }
      }
      final steps = GlobalKey<NavigatorState>();
      var closes = 0;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: ThemeData(platform: TargetPlatform.iOS),
            home: HostedSetupSteps(
              navigatorKey: steps,
              flow: f.flow,
              onClose: () => closes++,
              profileBuilder: (_) => const Text('Profile'),
            ),
          ),
        ),
      );
      OnboardingPage<void> page() =>
          tester.widget<Navigator>(find.byKey(steps)).pages.single
              as OnboardingPage<void>;
      ModalRoute<dynamic> route() =>
          ModalRoute.of(tester.element(find.byType(HostedConnectSheet).last))!;

      void expectBlockedAnnouncement(String title) {
        final label =
            '$title\n${hostedFlowProblemMessage(f.flow.problem, repairWaitCode: f.flow.repairWaitCode)}';
        final region = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.liveRegion == true &&
              widget.properties.label == label,
        );
        expect(region, findsOneWidget);
        expect(tester.widget<Semantics>(region).container, isTrue);
        expect(
          tester.getSemantics(region),
          matchesSemantics(
            label: label,
            isLiveRegion: true,
            isHeader: true,
            namesRoute: true,
          ),
        );
        final routeName = find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.namesRoute == true &&
              widget.properties.label == title,
        );
        expect(routeName, findsNothing);
      }

      Future<void> tapWithPendingRequest(
        String label, {
        bool waitForList = false,
        HostedFlowStage destination = HostedFlowStage.blocked,
      }) async {
        final before = page();
        final beforeRoute = route();
        final eligibilityBefore = f.count('/repair-eligibility');
        expect(before.key, const ValueKey(HostedFlowStage.blocked));
        final response = Completer<void>();
        if (waitForList) {
          f.beforeList = () => response.future;
        } else if (label == 'Re-pair identity' || label == 'Restart repair') {
          f.beforeStart = () => response.future;
        } else {
          f.beforeEligibility = () => response.future;
        }
        await tester.tap(find.text(label));
        await tester.pump();
        expect(f.flow.stage, HostedFlowStage.working);
        // Observe an actual intermediate loading frame, not two state updates
        // coalesced before a frame. It must not push an iOS replacement route.
        expect(page().key, before.key);
        expect(route(), same(beforeRoute));
        expect((beforeRoute as TransitionRoute).animation!.isCompleted, isTrue);
        response.complete();
        f.beforeEligibility = null;
        f.beforeStart = null;
        f.beforeList = null;
        await tester.pumpAndSettle();
        if (label == 'Re-pair identity' || label == 'Restart repair') {
          expect(f.count('/repair-eligibility'), eligibilityBefore);
        }
        expect(f.flow.stage, destination);
        if (destination == HostedFlowStage.blocked) {
          expect(page().key, before.key);
          expect(route(), same(beforeRoute));
        } else {
          expect(page().key, ValueKey(destination));
          expect(route(), isNot(same(beforeRoute)));
        }
      }

      // Ordinary retry and repair both load in place on their blocked page.
      f.currentHttp = 503;
      await f.flow.signInAccount();
      await tester.pumpAndSettle();
      expect(f.flow.problem, HostedFlowProblem.retry);
      expectBlockedAnnouncement('Let’s try that again');
      f.currentHttp = 200;
      f.eligibilityStatus = 429;
      await tapWithPendingRequest('Try again');
      expect(f.boundaryFailures, isEmpty);
      expect(f.flow.problem, HostedFlowProblem.repairWaiting);
      expect(find.text('Choose a different identity'), findsNothing);
      expect(find.text('Try again in 30 seconds.'), findsOneWidget);
      expectBlockedAnnouncement('Waiting to re-pair');
      expect(f.flow.repairWaitCode, 'identity_repair_cooldown');
      expect(f.login, isNull);
      f.retryCode = 'identity_repair_pending';
      await tapWithPendingRequest('Check again');
      expect(f.flow.repairWaitCode, 'identity_repair_pending');
      f.eligibilityStatus = 200;
      await tapWithPendingRequest('Check again');
      expect(
        find.textContaining('re-approved in Buzz desktop'),
        findsOneWidget,
      );
      expect(f.login, isNull); // Eligibility is not user confirmation.
      f.startHttp = 429;
      f.retryCode = 'too_many_attempts';
      f.retrySeconds = 3600;
      await tapWithPendingRequest('Re-pair identity');
      expect(
        find.textContaining('Too many identity repair attempts.'),
        findsOneWidget,
      );
      expect(find.text('Try again in 1 hour.'), findsOneWidget);
      f.startHttp = 200;
      f.eligibilityStatus = 429;
      f.retryCode = 'identity_repair_cooldown';
      f.retrySeconds = 61;
      await tapWithPendingRequest('Check again');
      expect(find.text('Try again in 2 minutes.'), findsOneWidget);
      f.eligibilityStatus = 200;
      await tapWithPendingRequest('Check again');
      // A genuine forward step still replaces the page once loading finishes.
      await tapWithPendingRequest(
        'Re-pair identity',
        destination: HostedFlowStage.signIn,
      );
      f.expireRepair = true;
      await f.returnFromLogin(tester);
      expect(find.text('Restart repair'), findsOneWidget);
      expect(await f.store.refusedKeys(), isEmpty);
      expect((await f.store.read())!.pubkey, f.keys.public);
      f.expireRepair = false;
      await tapWithPendingRequest(
        'Restart repair',
        destination: HostedFlowStage.signIn,
      );
      f.listHttp = 503;
      await f.returnFromLogin(tester);
      expect(f.repairedVerifications, 1);
      expect(f.count('/actions/status'), 2);
      expect(f.bound, f.keys.public);
      expect(await f.store.refusedKeys(), isEmpty);
      expect((await f.store.read())!.pubkey, f.keys.public);
      expect(f.flow.problem, HostedFlowProblem.retry);
      f.listHttp = 200;
      f.knownCommunities = [
        {'community_url': 'wss://community.example.org'},
      ];
      await tapWithPendingRequest(
        'Try again',
        waitForList: true,
        destination: HostedFlowStage.chooseCommunities,
      );
      await steps.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(closes, 1);
      expect(
        f.requests.any((r) => r.path.endsWith('/agent-consents')),
        isFalse,
      );
      semantics.dispose();
    },
  );

  testWidgets(
    'unavailable eligibility falls back without login or key release',
    (tester) async {
      final f = _Fixture();
      await f.initialize();
      addTearDown(f.dispose);
      f.eligibilityStatus = 404;
      await f.flow.signInAccount();
      expect(f.flow.problem, HostedFlowProblem.denied);
      expect(f.login, isNull);
      expect(await f.store.refusedKeys(), isEmpty);
      expect((await f.store.read())!.pubkey, f.keys.public);
    },
  );
}

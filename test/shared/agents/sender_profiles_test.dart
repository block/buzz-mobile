import 'package:buzz/shared/agents/quiet_agent_messages.dart';
import 'package:buzz/shared/mentions/agent_identity_provider.dart';
import 'package:buzz/shared/profile/user_cache_provider.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

final _agent = 'a' * 64;
final _person = 'b' * 64;

void main() {
  test('a sender the agent directory already read is admitted from it, and '
      'only the rest is asked for', () async {
    final session = _DirectorySession();
    final container = ProviderContainer(
      overrides: [relaySessionProvider.overrideWith(() => session)],
    );
    addTearDown(container.dispose);
    final owners = container.listen(agentOwnersProvider, (_, _) {});
    addTearDown(owners.close);
    await container.read(agentOwnersProvider.future);
    expect(session.profileQueries, [
      [_agent],
    ]);

    final ask = Provider<void>(
      (ref) => requestSenderProfiles(ref, [_agent, _person]),
    );
    container.read(ask);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(container.read(userCacheProvider)[_agent]?.displayName, 'Helper');
    expect(session.profileQueries, [
      [_agent],
      [_person],
    ]);
  });

  test('before the directory owner read ends, asking starts no directory '
      'read', () async {
    final session = _DirectorySession();
    final container = ProviderContainer(
      overrides: [relaySessionProvider.overrideWith(() => session)],
    );
    addTearDown(container.dispose);
    final ask = Provider<void>((ref) => requestSenderProfiles(ref, [_agent]));
    container.read(ask);
    await Future<void>.delayed(const Duration(milliseconds: 100));

    expect(session.directoryReads, 0);
    expect(session.profileQueries, [
      [_agent],
    ]);
  });
}

class _DirectorySession extends RelaySessionNotifier {
  var directoryReads = 0;
  final profileQueries = <List<String>>[];

  @override
  SessionState build() => const SessionState(status: SessionStatus.connected);

  @override
  Future<List<NostrEvent>> fetchHistory(
    NostrFilter filter, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (filter.kinds.contains(10100)) {
      directoryReads++;
      return [
        NostrEvent(
          id: 'directory',
          pubkey: _agent,
          createdAt: 1,
          kind: 10100,
          tags: const [],
          content: '{"display_name":"Helper","respond_to":"anyone"}',
          sig: 'sig',
        ),
      ];
    }
    final authors = [...?filter.authors];
    profileQueries.add(authors);
    return [
      for (final author in authors)
        if (author == _agent)
          NostrEvent(
            id: 'profile',
            pubkey: _agent,
            createdAt: 1,
            kind: 0,
            tags: const [],
            content: '{"name":"Helper"}',
            sig: 'sig',
          ),
    ];
  }
}

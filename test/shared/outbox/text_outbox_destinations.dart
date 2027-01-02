part of 'text_outbox_test.dart';

Future<void> _checkDestinations(
  TextOutboxStore store,
  TextOutboxStore Function() reopen,
  TextOutboxDelivery Function(_Relay, {required bool holdUnstamped}) delivery,
) async {
  final relay = _Relay();
  final here = _Config().build().baseUrl;
  const there = 'https://other.example.org';
  final all = <int>[];
  final visible = <int>[];
  final global = store.changes.listen(all.add);
  final local = store.changesFor(_scope).listen(visible.add);
  await store.enqueue(_otherSigner, 'other-key', _draft('other signer'));
  await store.enqueue(_otherCommunity, 'other', _draft('other relay'));
  await store.enqueue(_scope, 'old', _draft('old text'));
  await store.enqueue(
    _scope,
    'wrong',
    _draft('wrong address'),
    originRelay: there,
  );
  await store.removeCommunity(_otherCommunity.communityId);
  await store.list(_scope);
  await global.cancel();
  await local.cancel();
  expect(all, [1, 2, 3, 4, 5]);
  expect(visible, [3, 4, 5]);
  store = reopen();
  final runner = delivery(relay, holdUnstamped: true);
  final wakes = <TextOutboxWake>[];
  final subscription = store.deliverableChanges.listen(wakes.add);
  await runner.drain(_scope, () => true);
  await store.list(_scope);
  expect(wakes, isEmpty);
  await store.enqueue(_scope, 'new', _draft('new text'), originRelay: here);
  await runner.drain(_scope, () => true);
  expect(wakes, contains(_scope));
  await subscription.cancel();
  expect(relay.published.map((e) => e.content), ['new text']);
  final held = await store.list(_scope);
  expect(held.map((row) => row.draft.text), ['old text', 'wrong address']);
  expect(
    held.every(
      (row) => row.status == TextOutboxStatus.failed && row.signedEvent == null,
    ),
    isTrue,
  );
  for (final row in held) {
    await store.retry(_scope, row.id, originRelay: here);
  }
  expect((await store.list(_scope)).map((row) => row.originRelay), [
    here,
    there,
  ]);
  await runner.drain(_scope, () => true);
  expect(relay.published.map((e) => e.content), ['new text', 'old text']);
  final uncertain = _draft('lost acknowledgement');
  final event = _sign(uncertain);
  await store.enqueue(_scope, 'signed', uncertain, possiblySent: event);
  await runner.drain(_scope, () => true);
  final heldSigned = (await store.list(_scope)).last;
  expect(heldSigned.status, TextOutboxStatus.unconfirmed);
  expect(heldSigned.signedEvent?.id, event.id);
  await store.retry(_scope, 'signed', originRelay: here);
  await runner.drain(_scope, () => true);
  expect(relay.published.last.id, event.id);
  await store.enqueue(_scope, 'only', _draft('one membership'));
  await delivery(relay, holdUnstamped: false).drain(_scope, () => true);
  expect(relay.published.last.content, 'one membership');
  expect((await store.list(_scope)).single.draft.text, 'wrong address');
}

import 'package:buzz/features/channels/sent_from_thread.dart';
import 'package:buzz/features/channels/timeline_message.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final _rootId = 'a' * 64;
final _copyId = 'b' * 64;

TimelineMessage _message(
  String id, {
  List<List<String>> tags = const [],
  String? parentId,
  String? rootId,
}) => TimelineMessage(
  id: id,
  pubkey: 'c' * 64,
  createdAt: 100,
  content: id,
  tags: tags,
  parentId: parentId,
  rootId: rootId,
);

List<List<String>> _sentFrom([String? root, String? label]) => [
  ['buzz:sent-from-thread', root ?? _rootId, ?label],
  ['buzz:copy-of', 'd' * 64],
];

void main() {
  group('parseSentFromThread', () {
    test('reads the root id and optional label', () {
      final parsed = parseSentFromThread(
        _sentFrom(_rootId.toUpperCase(), ' hi '),
      );
      expect(parsed?.rootId, _rootId);
      expect(parsed?.label, 'hi');
      expect(parseSentFromThread(_sentFrom())?.label, isNull);
    });

    test('rejects a missing or invalid root id', () {
      expect(parseSentFromThread(const []), isNull);
      expect(parseSentFromThread(_sentFrom('not-hex')), isNull);
      expect(
        parseSentFromThread(const [
          ['buzz:sent-from-thread'],
        ]),
        isNull,
      );
    });
  });

  group('replyThreadHead', () {
    final original = _message(_rootId);

    test('a reply-less copy opens the original thread', () {
      final copy = _message(_copyId, tags: _sentFrom());
      final head = replyThreadHead(copy, [original, copy], hasReplies: false);
      expect(head.id, _rootId);
    });

    test('a copy with replies keeps its own thread', () {
      final copy = _message(_copyId, tags: _sentFrom());
      final head = replyThreadHead(copy, [original, copy], hasReplies: true);
      expect(head.id, _copyId);
    });

    test('a missing or invalid tag keeps the own thread', () {
      final plain = _message(_copyId);
      expect(
        replyThreadHead(plain, [original, plain], hasReplies: false).id,
        _copyId,
      );
      final invalid = _message(_copyId, tags: _sentFrom('xyz'));
      expect(
        replyThreadHead(invalid, [original, invalid], hasReplies: false).id,
        _copyId,
      );
    });

    test('an original that is not loaded keeps the own thread', () {
      final copy = _message(_copyId, tags: _sentFrom());
      expect(replyThreadHead(copy, [copy], hasReplies: false).id, _copyId);
      expect(sentFromThreadOriginal(copy, [copy], hasReplies: false), isNull);
    });

    test('a nested reply or a self reference is not redirected', () {
      final nested = _message(
        _copyId,
        tags: _sentFrom(),
        parentId: 'e' * 64,
        rootId: 'e' * 64,
      );
      expect(
        replyThreadHead(nested, [original, nested], hasReplies: false).id,
        _copyId,
      );
      final selfRef = _message(_copyId, tags: _sentFrom(_copyId));
      expect(
        replyThreadHead(selfRef, [selfRef], hasReplies: false).id,
        _copyId,
      );
    });

    test('an original that is itself a reply is not a thread head', () {
      final reply = _message(_rootId, parentId: 'e' * 64, rootId: 'e' * 64);
      final copy = _message(_copyId, tags: _sentFrom());
      expect(
        replyThreadHead(copy, [reply, copy], hasReplies: false).id,
        _copyId,
      );
    });
  });

  testWidgets('SentFromThreadLink shows the excerpt and handles taps', (
    tester,
  ) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Material(
          child: SentFromThreadLink(label: 'the excerpt', onTap: () => taps++),
        ),
      ),
    );
    expect(find.text('Sent from thread: the excerpt'), findsOneWidget);
    await tester.tap(find.byType(SentFromThreadLink));
    expect(taps, 1);
  });
}

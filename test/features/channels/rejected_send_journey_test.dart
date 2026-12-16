import 'dart:async';
import 'dart:io';

import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/channel_detail_page.dart';
import 'package:buzz/features/channels/text_outbox_provider.dart';
import 'package:buzz/features/channels/text_outbox_rows.dart';
import 'package:buzz/shared/outbox/text_outbox_store.dart';
import 'package:buzz/shared/relay/relay.dart';
import 'package:buzz/shared/theme/buzz_icons.dart';
import 'package:buzz/shared/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/fake_relay.dart';

const _channelId = '11111111-2222-4333-8444-555555555555';

final _channel = Channel(
  id: _channelId,
  name: 'general',
  channelType: 'stream',
  visibility: 'open',
  description: 'General discussion',
  createdBy: 'abc123',
  createdAt: DateTime(2025),
  memberCount: 5,
  isMember: true,
);

void main() {
  testWidgets('a send the relay refuses keeps its text, in the composer when '
      'it can and as a Not sent row when the composer has moved on', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final directory = Directory.systemTemp.createTempSync('rejected-send');
    addTearDown(() => directory.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final copied = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') copied.add(call.arguments);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final relay = FakeRelay();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...relay.overrides,
          savedPrefsProvider.overrideWithValue(prefs),
          appLifecycleProvider.overrideWith(_Resumed.new),
          textOutboxSupportedProvider.overrideWithValue(true),
          textOutboxScopeProvider.overrideWithValue((
            communityId: 'test-community',
            pubkey: relay.pubkey,
          )),
          textOutboxDirectoryProvider.overrideWith((_) async => directory),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            ref.watch(textOutboxRunnerProvider);
            return MaterialApp(
              theme: AppTheme.light(),
              home: ChannelDetailPage(channel: _channel),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The outbox reads and writes on another isolate, in real time.
    Future<void> settle() async {
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
    }

    String draft() =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;

    Future<void> type(String text) async {
      if (find.byType(TextField).evaluate().isEmpty) {
        await tester.tap(find.text('Message'));
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byType(TextField), text);
      await tester.pumpAndSettle();
    }

    /// Sends [text] to a relay that answers [reason] only after the person
    /// has started [next], when [next] is given.
    Future<void> sendRefused(String text, String reason, {String? next}) async {
      // The last failure's snackbar covers the send button until it leaves.
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      final answer = Completer<void>();
      relay.rejectNext(
        reason,
        after: answer.future,
        match: (event) =>
            event.kind == EventKind.streamMessage && event.content == text,
      );
      await type(text);
      await tester.tap(find.byIcon(BuzzIcons.arrowUp));
      await tester.pump();
      expect(draft(), isEmpty, reason: 'the send cleared the composer');
      if (next != null) {
        // The row for the send in flight keeps animating, so it never settles.
        await tester.enterText(find.byType(TextField), next);
        await tester.pump();
      }
      answer.complete();
      await settle();
    }

    List<String> published() => [
      for (final event in relay.published)
        if (event.kind == EventKind.streamMessage) event.content,
    ];

    // Nothing new was typed: the text goes back, and there is no second copy.
    await sendRefused('first', 'invalid: not allowed');
    expect(draft(), 'first');
    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.text('Not sent'), findsNothing);

    // A passing refusal is the sender's to retry: behavior is unchanged.
    await tester.enterText(find.byType(TextField), '');
    await sendRefused('second', 'rate-limited: slow down', next: 'newer');
    expect(draft(), 'newer');
    expect(find.text('Not sent'), findsNothing);

    // A final refusal after a newer draft would lose the text; it waits as a
    // row instead, and the newer draft stays where it is.
    await tester.enterText(find.byType(TextField), '');
    await sendRefused('third', 'restricted: not allowed here', next: 'newest');
    expect(draft(), 'newest');
    expect(find.byType(TextOutboxRows), findsOneWidget);
    expect(find.text('Not sent'), findsOneWidget);
    expect(find.text('third'), findsOneWidget);
    expect(find.bySemanticsLabel('Retry: third'), findsOneWidget);
    // Saving it did not send it again.
    expect(published().where((c) => c == 'third'), hasLength(1));

    await tester.tap(find.text('Copy text'));
    await tester.pump();
    expect(copied, [
      {'text': 'third'},
    ]);

    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    // The confirmation's own button is the second Discard on screen.
    await tester.tap(find.text('Discard').last);
    await settle();
    expect(find.text('Not sent'), findsNothing);
    // The confirmation took focus, and the composer folded with its draft.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('collapsed-composer-input')),
        matching: find.textContaining('newest'),
      ),
      findsOneWidget,
    );
  });
}

class _Resumed extends AppLifecycleNotifier {
  @override
  AppLifecycleState build() => AppLifecycleState.resumed;
}

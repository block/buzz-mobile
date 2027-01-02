import 'package:buzz/features/channels/live_dictation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:record/record.dart';

void main() {
  testWidgets(
    'a write failure returns the audio path without a sendable transcript',
    (tester) async {
      const channel = MethodChannel('buzz/transcription');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'endLive'
            ? {'path': 'partial.m4a', 'partial': true, 'text': 'Incomplete'}
            : null,
      );
      final backend = LiveDictationBackend((_) {});
      await backend.start(const RecordConfig(), path: 'partial.m4a');
      expect(await backend.stop(), 'partial.m4a');
      expect(backend.partialRecording, isTrue);
      expect(backend.finalTranscript, isNull);
      await backend.dispose();
    },
  );
  testWidgets('only the active interruption suppresses direct Send', (
    tester,
  ) async {
    const channel = MethodChannel('buzz/transcription');
    final messenger = tester.binding.defaultBinaryMessenger;
    late String id;
    messenger.setMockMethodCallHandler(channel, (call) async {
      id = call.arguments['id'] as String;
      return call.method == 'endLive'
          ? {'path': 'partial.m4a', 'text': 'Prefix'}
          : null;
    });
    final backend = LiveDictationBackend((_) {});
    await backend.start(const RecordConfig(), path: 'partial.m4a');
    Future<void> interrupt(String owner) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('interrupted', {'id': owner}),
        ),
        (_) {},
      );
    }

    await interrupt('previous');
    expect(backend.partialRecording, isFalse);
    await interrupt(id);
    await interrupt(id);
    await backend.interrupted;
    expect(await backend.stop(), 'partial.m4a');
    expect(backend.partialRecording, isTrue);
    expect(backend.finalTranscript, isNull);
    await backend.dispose();
  });

  testWidgets('live text and waveform belong to the current capture only', (
    tester,
  ) async {
    const channel = MethodChannel('buzz/transcription');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'endLive'
          ? {'path': 'test.m4a', 'text': 'First sentence.'}
          : null;
    });
    final text = <String>[];
    final backend = LiveDictationBackend(text.add);
    await backend.start(const RecordConfig(), path: 'test.m4a');
    final id = calls.single.arguments['id'] as String;
    Future<void> preview(String owner, Object value) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('preview', {'id': owner, 'value': value}),
        ),
        (_) {},
      );
    }

    final level = backend
        .onAmplitudeChanged(const Duration(milliseconds: 80))
        .first;
    await preview('other', 'stale');
    await preview(id, -12.0);
    expect((await level).current, -12);
    await preview(id, 'First');
    await preview(id, 'First sentence');
    expect(await backend.stop(), 'test.m4a');
    expect(backend.finalTranscript, 'First sentence.');
    await preview(id, 'late');
    await backend.dispose();
    expect(text, ['First', 'First sentence']);
    expect(calls.last.arguments['discard'], isFalse);
    expect(calls.length, 2);
  });
}

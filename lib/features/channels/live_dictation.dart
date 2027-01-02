import 'dart:async';

import 'package:flutter/services.dart';
import 'package:record/record.dart';
import 'package:uuid/uuid.dart';

import 'voice_note_recording.dart';

/// The native tap writes the same audio that drives the live preview.
class LiveDictationBackend
    implements
        VoiceNoteRecorderBackend,
        FinalizedDictation,
        InterruptibleDictation {
  final _interruption = Completer<void>();
  @override
  Future<void> get interrupted => _interruption.future;

  LiveDictationBackend(this.onText);
  final void Function(String) onText;
  static const _channel = MethodChannel('buzz/transcription');
  static LiveDictationBackend? _active;
  final _id = const Uuid().v4();
  final _levels = StreamController<Amplitude>.broadcast();
  @override
  String? finalTranscript;
  @override
  bool partialRecording = false;
  bool _started = false;

  @override
  Future<bool> hasPermission() async {
    final recorder = AudioRecorder();
    try {
      return await recorder.hasPermission();
    } finally {
      await recorder.dispose();
    }
  }

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    finalTranscript = null;
    partialRecording = false;
    await _channel.invokeMethod<void>('beginLive', {'id': _id, 'path': path});
    _active = this;
    _started = true;
    _channel.setMethodCallHandler((call) async {
      if (!_started || call.arguments['id'] != _id) return;
      if (call.method == 'interrupted') {
        partialRecording = true;
        if (!_interruption.isCompleted) _interruption.complete();
        return;
      }
      if (call.method != 'preview' || partialRecording) return;
      final value = call.arguments['value'];
      if (value is String) onText(value);
      if (value is double) _levels.add(Amplitude(current: value, max: 0));
    });
  }

  @override
  Stream<Amplitude> onAmplitudeChanged(Duration interval) => _levels.stream;

  Future<String?> _end(bool discard) async {
    if (!_started) return null;
    _started = false;
    if (identical(_active, this)) {
      _active = null;
      _channel.setMethodCallHandler(null);
    }
    final result = await _channel.invokeMapMethod<String, Object?>('endLive', {
      'id': _id,
      'discard': discard,
    });
    partialRecording =
        !discard && (partialRecording || result?['partial'] == true);
    if (partialRecording) return result?['path'] as String?;
    final text = (result?['text'] as String?)?.trim();
    if (!discard && text != null && text.isNotEmpty) finalTranscript = text;
    return result?['path'] as String?;
  }

  @override
  Future<String?> stop() => _end(false);

  @override
  Future<void> cancel() async {
    await _end(true);
  }

  @override
  Future<void> dispose() async {
    await cancel();
    await _levels.close();
  }
}

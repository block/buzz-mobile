part of '../compose_bar.dart';

// The relay may acknowledge this submission after a new recording has begun.
class _DictationSubmission {
  _DictationSubmission(this.valid);
  final bool Function() valid;
  final inserted = Completer<void>();
}

class _ComposerVoiceNote {
  const _ComposerVoiceNote({
    required this.sendRecording,
    required this.onStopping,
    required this.sendEnabled,
    required this.start,
    required this.startTranscription,
    required this.transcriptionPanel,
    required this.isDictating,
    required this.transcription,
    required this.onKeyboardHidden,
    required this.onDraftIdentityChanged,
    required this.insertedTranscriptionId,
    required ValueNotifier<bool> isPreparing,
    required ValueNotifier<bool> isRecording,
    required ValueChanged<VoiceNoteRecording> onRecorded,
  }) : _isPreparing = isPreparing,
       _isRecording = isRecording,
       _onRecorded = onRecorded;

  final ValueChanged<VoiceNoteRecording> sendRecording;
  final VoidCallback onStopping;
  final bool sendEnabled;
  final VoidCallback start;
  final VoidCallback startTranscription;
  final Widget? transcriptionPanel;
  final bool isDictating;
  final ComposerTranscription transcription;
  final VoidCallback onKeyboardHidden;
  final VoidCallback onDraftIdentityChanged;

  /// The recording whose transcript the editor's next draft snapshot carries.
  final ObjectRef<String?> insertedTranscriptionId;

  final ValueNotifier<bool> _isPreparing;
  final ValueNotifier<bool> _isRecording;
  final ValueChanged<VoiceNoteRecording> _onRecorded;

  bool get usesInactiveWidth =>
      defaultTargetPlatform == TargetPlatform.iOS &&
      (transcriptionPanel is ComposerTranscribingLabel ||
          transcription.pendingStop.value ||
          (isDictating && (isPreparing || isRecording)));
  bool get isPreparing => _isPreparing.value;
  bool get isRecording => _isRecording.value;
  Widget? get recorder => buildRecorder();
  Widget? buildRecorder({
    Animation<double>? turns,
    TextStyle? textStyle,
    bool reduceMotion = false,
  }) =>
      transcriptionPanel ??
      (isRecording
          ? VoiceNoteComposerRecorder(
              isDictation: isDictating,
              cancelTurns: turns,
              transcriptStyle: textStyle,
              reduceMotion: reduceMotion,
              onCancel: () => _isRecording.value = false,
              onRecorded: _onRecorded,
              onSendRecording: isDictating ? sendRecording : null,
              onStopping: isDictating ? onStopping : null,
              sendEnabled: sendEnabled,
              onStopFailed: isDictating ? transcription.stopFailed : null,
            )
          : transcription.pendingStop.value
          ? Semantics(liveRegion: true, child: const Text('Saving recording…'))
          : null);
}

({Animation<double> turns, Widget? recorder, bool hasDraft}) _useMicRow(
  _ComposerVoiceNote voiceNote,
  bool reducedMotion,
  TextEditingController controller,
  TextStyle? textStyle,
) {
  final turns = _useDictationTurns(voiceNote, reducedMotion);
  // Read after draft hydration, which cannot schedule another build.
  final hasDraft = useListenableSelector(
    controller,
    () => controller.text,
  ).isNotEmpty;
  return (
    turns: turns,
    recorder: voiceNote.buildRecorder(
      turns: turns,
      reduceMotion: reducedMotion,
      textStyle: textStyle ?? chatBodyTextStyle,
    ),
    hasDraft:
        hasDraft && (!voiceNote.usesInactiveWidth || voiceNote.isRecording),
  );
}

Animation<double> _useDictationTurns(
  _ComposerVoiceNote voiceNote,
  bool reducedMotion,
) {
  final dictating = voiceNote.isRecording && voiceNote.isDictating;
  final dictationRotation = useAnimationController(
    duration: dictationEntryDuration,
    reverseDuration: const Duration(milliseconds: 160),
  );
  useEffect(() {
    if (reducedMotion) {
      dictationRotation.value = dictating ? 1 : 0;
    } else if (dictating) {
      dictationRotation.forward();
    } else {
      dictationRotation.reverse();
    }
    return null;
  }, [dictating, reducedMotion]);
  return dictationRotation
      .drive(CurveTween(curve: Curves.easeInOut))
      .drive(Tween<double>(begin: 0, end: -0.125));
}

bool _voiceNoteFullWidth(
  _ComposerVoiceNote voiceNote,
  List<_PendingAttachment> attachments,
) {
  if (voiceNote.usesInactiveWidth) return false;
  return voiceNote.transcriptionPanel != null ||
      voiceNote.transcription.pendingStop.value ||
      voiceNote.isPreparing ||
      voiceNote.isRecording ||
      attachments.any((item) => item.kind == DraftAttachmentKind.voiceNote);
}

_ComposerVoiceNote _useComposerVoiceNote({
  required BuildContext context,
  required WidgetRef ref,
  required _MarkdownEditingController controller,
  required String scope,
  required String draftKey,
  required ValueNotifier<_InputTool?> inputTool,
  required FocusNode focusNode,
  required ValueNotifier<bool> isComposerExpanded,
  required ValueNotifier<_AttachmentSurface> attachmentSurface,
  required ValueNotifier<String?> uploadError,
  required ObjectRef<Future<void> Function(_DictationSubmission)?> sendDraft,
  required String? destination,
  required String? Function()? readDestination,
  required ValueNotifier<bool> isSending,
  required ObjectRef<int> draftRevision,
  required _DraftAttachments attachments,
}) {
  final owner = useRef(scope)..value = scope;
  final isPreparing = useState(false);
  final isRecording = useState(false);
  final dictating = useState(false);
  final availabilityCheck = useRef<Object?>(null);
  final insertedTranscriptionId = useRef<String?>(null);
  final currentDestination = useRef(destination)..value = destination;
  final currentPicker = useRef(readDestination)..value = readDestination;
  final tappedDestination = useRef<String?>(null);
  final recordingToken = useRef<Object?>(null);
  bool Function() snapshot() {
    final revision = draftRevision.value;
    final text = controller.text;
    final bindings = [for (final m in controller.bindings) m.toDraft()];
    final invalid = controller.mentionsInvalid;
    return () =>
        context.mounted &&
        owner.value == scope &&
        revision == draftRevision.value &&
        text == controller.text &&
        invalid == controller.mentionsInvalid &&
        listEquals(bindings, [
          for (final m in controller.bindings) m.toDraft(),
        ]);
  }

  final visibleDraft = useRef<bool Function()?>(null);
  final transcript = useComposerTranscription(
    context: context,
    ref: ref,
    scope: scope,
    draftKey: draftKey,
    draftRevision: draftRevision,
    onText: (text, recordingId, send) {
      final target = tappedDestination.value;
      bool sameTarget() =>
          currentDestination.value == target &&
          (currentPicker.value == null || currentPicker.value!() == target);
      final confirmed =
          send && visibleDraft.value?.call() == true && sameTarget();
      final existing = controller.text;
      final separator =
          existing.isEmpty || existing.endsWith(' ') || existing.endsWith('\n')
          ? ''
          : ' ';
      final result = '$existing$separator$text';
      // The editor's own draft snapshot saves this text, the mentions bound in
      // the editor and the recording's identity together, in one write.
      insertedTranscriptionId.value = recordingId;
      try {
        controller.value = TextEditingValue(
          text: result,
          selection: TextSelection.collapsed(offset: result.length),
        );
      } finally {
        insertedTranscriptionId.value = null;
      }
      if (confirmed) {
        final unchanged = snapshot();
        return () async {
          final submission = _DictationSubmission(
            () => unchanged() && sameTarget(),
          );
          if (submission.valid()) {
            final delivery = sendDraft.value!(submission);
            await Future.any([submission.inserted.future, delivery]);
          }
        };
      }
      isComposerExpanded.value = true;
      focusNode.requestFocus();
      return null;
    },
  );

  final resetForDraftIdentityChange = useCallback(() {
    isPreparing.value = false;
    isRecording.value = false;
    dictating.value = false;
    availabilityCheck.value = null;
  }, [isPreparing, isRecording, dictating, availabilityCheck]);

  void beginRecording() {
    if (!isPreparing.value) return;
    isPreparing.value = false;
    isRecording.value = true;
  }

  void start({bool transcribe = false}) {
    if (transcript.busy.value ||
        transcript.pendingStop.value ||
        transcript.panel != null ||
        isPreparing.value ||
        isRecording.value) {
      return;
    }
    availabilityCheck.value = null;
    dictating.value = transcribe;
    if (attachments.hasMedia) {
      uploadError.value = 'A voice note must be the only attachment.';
      return;
    }
    if (!transcribe && !attachments.accepts(1)) return;
    attachmentSurface.value = _AttachmentSurface.closed;
    isComposerExpanded.value = false;
    _dismissComposerKeyboard(focusNode);
    if (ref.read(huddleSessionProvider).isInSession) {
      uploadError.value = 'Leave the Huddle before recording a voice note.';
      return;
    }
    uploadError.value = null;
    draftRevision.value += 1;
    recordingToken.value = Object();
    visibleDraft.value = transcribe ? snapshot() : null;
    isPreparing.value = true;
    // Swap the mic for Stop before the keyboard starts moving the dock.
    if ((transcribe && defaultTargetPlatform == TargetPlatform.iOS) ||
        View.of(context).viewInsets.bottom == 0) {
      beginRecording();
    }
  }

  Future<void> startTranscription() async {
    if (availabilityCheck.value != null || transcript.pendingStop.value) return;
    final request = Object();
    availabilityCheck.value = request;
    var available = false;
    try {
      available = await transcript.isAvailable().timeout(
        const Duration(seconds: 5),
      );
    } catch (_) {
      // A missing or unresponsive native recognizer cannot handle dictation.
    }
    if (!context.mounted || availabilityCheck.value != request) return;
    availabilityCheck.value = null;
    if (!available) {
      uploadError.value =
          'Dictation isn’t available on this device or language.';
      return;
    }
    inputTool.value = null;
    start(transcribe: true);
  }

  void complete(VoiceNoteRecording recording) {
    draftRevision.value += 1;
    uploadError.value = null;
    attachments.add([
      _PendingAttachment(
        file: recording.file,
        kind: DraftAttachmentKind.voiceNote,
        deleteAfterUse: true,
        duration: recording.duration,
        waveform: normalizeVoiceNoteWaveform(recording.waveform),
      ),
    ]);
    isRecording.value = false;
  }

  Future<void> finishDictation(VoiceNoteRecording recording, bool send) async {
    final token = recordingToken.value;
    final completion = transcript.complete(recording, send);
    // Keep the recorder and its expanded state through the draft write.
    if (recording.finalTranscript != null) {
      await completion;
    } else {
      unawaited(completion);
    }
    if (context.mounted &&
        owner.value == scope &&
        recordingToken.value == token) {
      isRecording.value = false;
    }
  }

  return _ComposerVoiceNote(
    onStopping: () {
      tappedDestination.value = destination;
      transcript.stopping();
    },
    sendEnabled: !isSending.value,
    start: start,
    startTranscription: () => unawaited(startTranscription()),
    transcriptionPanel: transcript.panel,
    isDictating: dictating.value,
    transcription: transcript,
    onKeyboardHidden: beginRecording,
    onDraftIdentityChanged: resetForDraftIdentityChange,
    insertedTranscriptionId: insertedTranscriptionId,
    isPreparing: isPreparing,
    isRecording: isRecording,
    sendRecording: (recording) => unawaited(finishDictation(recording, true)),
    onRecorded: dictating.value
        ? (recording) => unawaited(finishDictation(recording, false))
        : complete,
  );
}

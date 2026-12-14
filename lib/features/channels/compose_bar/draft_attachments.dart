part of '../compose_bar.dart';

_DraftAttachments _useDraftAttachments(
  WidgetRef ref,
  String key,
  String identity,
  ValueNotifier<int> preparing,
  ValueNotifier<String?> error, {
  required bool queuedEdit,
  required String channelId,
  required String? threadHeadId,
}) {
  final items = useMemoized(
    () => _DraftAttachments(
      ref.read(draftFilesProvider),
      ref.read(composeDraftsProvider.notifier),
      preparing,
      error,
      queuedEdit,
      ref.context,
      key,
      channelId,
      threadHeadId,
    ),
    [key, identity],
  );
  useEffect(() => items.dispose, [items]);
  return useListenable(items);
}

/// One editor lifetime. Only the draft store can delete durable files. The
/// editor still owns temporary captures until it has made its private copy.
class _DraftAttachments extends ValueNotifier<List<_PendingAttachment>> {
  _DraftAttachments(
    this.files,
    this.drafts,
    this.preparing,
    this.error,
    this.queuedEdit,
    this.context,
    this.key,
    this.channelId,
    this.threadHeadId,
  ) : scope = drafts.scope,
      super(const []);

  final DraftFiles files;
  final ComposeDraftsNotifier drafts;
  final String scope;
  final ValueNotifier<int> preparing;
  final ValueNotifier<String?> error;
  final bool queuedEdit;
  final BuildContext context;
  final String key;
  final String channelId;
  final String? threadHeadId;
  bool active = true;
  bool updating = false;
  bool get current => active && scope == drafts.scope;
  // A photo-only draft is occupied even while its file is opening. Don't
  // insert a suggested recipient or start a recording in that interval.
  bool get hasMedia => saved.isNotEmpty || value.isNotEmpty || _adding > 0;
  bool _addingVoice = false;
  bool get hasVoiceNote =>
      _addingVoice ||
      saved.any((item) => item.kind == DraftAttachmentKind.voiceNote) ||
      value.any((item) => item.kind == DraftAttachmentKind.voiceNote);
  bool get unsaved =>
      preparing.value > _restoring ||
      saved.any((item) => item.temporary != null) ||
      value.any((item) => item.saved == null);
  static const missingFile =
      'Attachment unavailable. Remove it or reopen to retry.';
  bool get unavailable =>
      value.any((item) => item.localFile == null && item.gif == null);
  Future<void> _tail = Future.value();
  int _generation = 0;
  int _adding = 0;
  int _restoring = 0;
  bool _stagedHere = false;

  // An initial thread route briefly builds the parent composer. Loading its
  // existing draft is safe to interrupt. Picking or staging new media isn't.
  bool get holdsWork =>
      preparing.value > _restoring || (_stagedHere && value.isNotEmpty);

  List<DraftAttachment> saved = const [];
  VoidCallback? cancel;

  @override
  void dispose() {
    active = false;
    unawaited(_deleteOwnedAttachments(value));
    super.dispose();
  }

  void _enqueue(Future<void> Function() operation, {bool restoring = false}) {
    if (restoring) _restoring++;
    preparing.value++;
    _tail = _tail.then((_) => operation()).whenComplete(() {
      if (restoring) _restoring--;
      if (context.mounted) preparing.value--;
    });
  }

  Future<void> get ready => _tail;

  void add(List<_PendingAttachment> batch) {
    if (!current) {
      unawaited(_deleteOwnedAttachments(batch));
      return;
    }
    _stagedHere = true;
    if (queuedEdit) {
      value = [...value, ...batch];
      return;
    }
    final keep = drafts.pendingCopy(key, channelId, threadHeadId);
    final ticket = _generation;
    final voice = batch.any(
      (item) => item.kind == DraftAttachmentKind.voiceNote,
    );
    if (voice) _addingVoice = true;
    _adding++;
    _enqueue(() async {
      final retained = <_PendingAttachment>[];
      try {
        final full =
            value.length + batch.length > 32 ||
            (!saved.any((item) => item.leaf != null) &&
                !drafts.hasAttachmentSlot);
        for (final item in batch) {
          if (item.gif case final gif?) {
            retained.add(
              _PendingAttachment.gif(
                gif,
                saved: DraftAttachment(
                  kind: DraftAttachmentKind.gif,
                  name: gif.title,
                  url: gif.url,
                  preview: gif.preview,
                ),
              ),
            );
            continue;
          }
          XFile? copy;
          try {
            if (!full) {
              copy = await files.copy(scope, item.file);
              if (copy == null) {
                // Hosts without a mobile storage directory keep temporary files.
                retained.add(item);
                continue;
              }
            }
          } catch (_) {
            // Keep this source for retry alongside successfully copied items.
          }
          if (copy == null && current) {
            error.value = 'Couldn’t save attachments. Send before leaving.';
          }
          final record = DraftAttachment(
            kind: item.kind,
            name: item.file.name,
            leaf: copy == null ? null : p.basename(copy.path),
            temporary: copy == null ? item.file : null,
            ownsTemporary: copy == null && item.deleteAfterUse,
            mime: item.file.mimeType,
            duration: item.duration,
            waveform: item.waveform,
          );
          retained.add(
            _PendingAttachment(
              file: copy ?? item.file,
              kind: item.kind,
              saved: record,
              duration: item.duration,
              waveform: item.waveform,
            ),
          );
        }
      } finally {
        _adding--;
        if (voice) _addingVoice = false;
      }
      final records = [for (final item in retained) ?item.saved];
      if (!current || ticket != _generation) {
        if (records.isEmpty || !await keep(records)) return;
      } else {
        value = [...value, ...retained];
        if (!await drafts.pendingWrite) return;
      }
      for (var i = 0; i < retained.length; i++) {
        if (batch[i].deleteAfterUse && retained[i].saved?.leaf != null) {
          await _deleteXFile(batch[i].file);
        }
      }
    });
  }

  // Keep metadata intact while resolving files. A keystroke during the
  // read must not save a text-only snapshot over the draft.
  void restore(List<DraftAttachment> records) {
    if (listEquals(records, saved)) return;
    final ticket = ++_generation;
    _stagedHere = false;
    saved = records;
    void replace(List<_PendingAttachment> items) {
      if (!current || ticket != _generation) return;
      updating = true;
      unawaited(_deleteOwnedAttachments(value));
      value = items;
      updating = false;
      if (unavailable) {
        error.value = missingFile;
      }
    }

    if (records.isEmpty) {
      replace(const []);
      return;
    }
    _enqueue(() async {
      final items = <_PendingAttachment>[];
      for (final item in records) {
        if (!current || ticket != _generation) return;
        if (item.kind == DraftAttachmentKind.gif) {
          items.add(
            _PendingAttachment.gif(
              ComposerGif(
                item.url!,
                item.preview!,
                () async {},
                title: item.name,
              ),
              saved: item,
            ),
          );
          continue;
        }
        XFile? file;
        try {
          file = await files.open(scope, item);
        } catch (_) {
          // Leave a removable row and refuse to send an incomplete message.
        }
        items.add(
          _PendingAttachment(
            file: file,
            saved: item,
            kind: item.kind,
            duration: item.duration,
            waveform: item.waveform,
          ),
        );
      }
      replace(items);
    }, restoring: true);
  }

  Future<bool> Function(bool)? beginUpload(VoidCallback clear) {
    if (queuedEdit) return null;
    updating = true;
    try {
      clear();
      saved = const [];
      return drafts.beginUpload(key);
    } finally {
      updating = false;
    }
  }

  void cancelUpload(
    UploadCancellationToken? token,
    ObjectRef<int> generation,
    ValueNotifier<int> count,
    ValueNotifier<double> progress,
  ) {
    token?.cancel();
    cancel?.call();
    generation.value++;
    count.value = 0;
    progress.value = 0;
  }

  void restoreAfterFailure(List<_PendingAttachment> items) {
    updating = true;
    saved = [for (final item in items) ?item.saved];
    value = items;
    updating = false;
  }
}

Future<void> _finishAttachmentUpload(
  Future<bool> Function(bool)? finish,
  bool sent,
  ScaffoldMessengerState? messenger,
) async {
  if (finish == null ||
      await finish(sent) ||
      !sent ||
      messenger?.mounted != true) {
    return;
  }
  messenger!.showFeedbackSnackBar(
    const SnackBar(
      content: Text(
        'Sent, but the draft may reappear. Check the conversation before resending.',
      ),
    ),
    kind: ToastKind.error,
  );
}

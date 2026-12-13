part of '../compose_bar.dart';

_DraftAttachments _useDraftAttachments(
  WidgetRef ref,
  String key,
  String identity,
  ValueNotifier<int> preparing,
  ValueNotifier<String?> error, {
  required bool queuedEdit,
}) {
  final items = useMemoized(
    () => _DraftAttachments(
      ref.read(draftFilesProvider),
      ref.read(composeDraftsProvider.notifier),
      preparing,
      error,
      queuedEdit,
      ref.context,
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
  ) : scope = drafts.scope,
      super(const []);

  final DraftFiles files;
  final ComposeDraftsNotifier drafts;
  final String scope;
  final ValueNotifier<int> preparing;
  final ValueNotifier<String?> error;
  final bool queuedEdit;
  final BuildContext context;
  bool active = true;
  bool updating = false;
  bool get current => active && scope == drafts.scope;
  // A photo-only draft is occupied even while its file is opening. Don't
  // insert a suggested recipient or start a recording in that interval.
  bool get hasMedia => saved.isNotEmpty || value.isNotEmpty || _adding > 0;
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
    final ticket = _generation;
    _adding++;
    _enqueue(() async {
      final retained = <_PendingAttachment>[];
      try {
        if (value.length + batch.length > 32 ||
            (saved.isEmpty && !drafts.hasAttachmentSlot)) {
          throw StateError('Draft attachment limit');
        }
        for (final item in batch) {
          if (!current || ticket != _generation) break;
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
          final copy = await files.copy(scope, item.file);
          if (copy == null) {
            // Hosts without a mobile storage directory retain their temporary files.
            retained.add(item);
            continue;
          }
          final record = DraftAttachment(
            kind: item.kind,
            name: item.file.name,
            leaf: p.basename(copy.path),
            mime: item.file.mimeType,
            duration: item.duration,
            waveform: item.waveform,
          );
          retained.add(
            _PendingAttachment(
              file: copy,
              kind: item.kind,
              saved: record,
              duration: item.duration,
              waveform: item.waveform,
            ),
          );
        }
      } catch (_) {
        if (current && ticket == _generation) {
          // The source is still usable. Leave it available for an immediate send.
          value = [...value, ...batch];
          error.value = 'Couldn’t save attachments. Send before leaving.';
          await files.remove(scope, [
            for (final item in retained) ?item.saved?.leaf,
          ]);
          return;
        }
      } finally {
        _adding--;
      }
      if (!current || ticket != _generation) {
        await files.remove(scope, [
          for (final item in retained) ?item.saved?.leaf,
        ]);
        await _deleteOwnedAttachments(batch);
        return;
      }
      value = [...value, ...retained];
      await drafts.pendingWrite;
      await _deleteOwnedAttachments(
        batch.where((item) => item.deleteAfterUse && !retained.contains(item)),
      );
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

  void Function(bool)? beginUpload(String key, VoidCallback clear) {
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

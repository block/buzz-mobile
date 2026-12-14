import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../outbox/text_outbox_store.dart';

enum DraftAttachmentKind { image, video, voiceNote, file, gif }

/// Only the opaque leaf is a path component. Neither the picker path nor the
/// application container's absolute path survives an install over this one.
class DraftAttachment {
  const DraftAttachment({
    required this.kind,
    required this.name,
    this.leaf,
    this.temporary,
    this.ownsTemporary = false,
    this.mime,
    this.duration,
    this.waveform = const [],
    this.url,
    this.preview,
  });

  // Keep a future or malformed record removable and round-trip it on edits.
  // Its serialized path can never be used to open a file.
  factory DraftAttachment.unreadable(Object? raw) => _UnreadableAttachment(raw);

  final DraftAttachmentKind kind;
  final String name;
  final String? leaf;
  // A failed copy can still be sent from this process. Never serialize a
  // picker path. A restart must show the missing item and block partial send.
  final XFile? temporary;
  final bool ownsTemporary;
  final String? mime;
  final Duration? duration;
  final List<double> waveform;
  final String? url;
  final String? preview;

  bool get unreadable => this is _UnreadableAttachment;

  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'name': name,
    if (leaf == null && kind != DraftAttachmentKind.gif) 'unavailable': true,
    if (leaf != null) 'file': leaf,
    if (mime != null) 'mime': mime,
    if (duration != null) 'ms': duration!.inMilliseconds,
    if (waveform.isNotEmpty) 'waveform': waveform,
    if (url != null) 'url': url,
    if (preview != null) 'preview': preview,
  };

  static final _leaf = RegExp(r'^[0-9a-f]{32}(\.[A-Za-z0-9]{1,10})?$');
  static DraftAttachment? fromJson(Object? raw) {
    if (raw is! Map || raw['name'] is! String) return null;
    final kind = DraftAttachmentKind.values
        .where((k) => k.name == raw['kind'])
        .firstOrNull;
    if (kind == null) return null;
    final name = raw['name'] as String;
    if (kind == DraftAttachmentKind.gif) {
      final url = raw['url'];
      final preview = raw['preview'];
      if (url is! String ||
          Uri.tryParse(url)?.scheme != 'https' ||
          preview is! String ||
          Uri.tryParse(preview)?.scheme != 'https') {
        return null;
      }
      return DraftAttachment(
        kind: kind,
        name: name,
        url: url,
        preview: preview,
      );
    }
    final leaf = raw['file'];
    if (leaf == null && raw['unavailable'] == true) {
      return DraftAttachment(kind: kind, name: name);
    }
    if (leaf is! String || !_leaf.hasMatch(leaf)) return null;
    return DraftAttachment(
      kind: kind,
      name: name,
      leaf: leaf,
      mime: raw['mime'] is String ? raw['mime'] as String : null,
      duration: raw['ms'] is int
          ? Duration(milliseconds: raw['ms'] as int)
          : null,
      waveform: [
        if (raw['waveform'] case final List values)
          for (final value in values.whereType<num>()) value.toDouble(),
      ],
    );
  }
}

class _UnreadableAttachment extends DraftAttachment {
  _UnreadableAttachment(this.raw)
    : super(kind: DraftAttachmentKind.file, name: '');
  final Object? raw;
  @override
  Map<String, dynamic> toJson() => raw is Map<String, dynamic>
      ? raw as Map<String, dynamic>
      : {'unreadable': raw};
}

// XFile on mobile ignores its name argument. Keep the document's name for
// preview and upload without letting that name choose the destination path.
class _DraftFile extends XFile {
  _DraftFile(super.path, this.name, {super.mimeType});
  @override
  final String name;
}

final draftFilesProvider = Provider<DraftFiles>(
  (ref) => DraftFiles(() => ref.read(textOutboxDirectoryProvider.future)),
);

/// The outbox directory already excludes its children from device backups.
/// Files are immutable, with one owner, and never live in the media cache.
class DraftFiles {
  DraftFiles(this._root);
  final Future<Directory?> Function() _root;
  final _sweeps = <String, Future<void>>{};

  Future<Directory?> _directory(String scope) async {
    final root = await _root();
    if (root == null) return null;
    final id = sha256.convert(utf8.encode(scope)).toString();
    return Directory(p.join(root.path, 'drafts', id));
  }

  /// Recover from death between a file operation and the prefs commit.
  /// New writes wait for this one scan of their own account.
  void reconcile(String scope, Set<String> live) {
    _sweeps.putIfAbsent(scope, () async {
      try {
        final dir = await _directory(scope);
        if (dir == null || !await dir.exists()) return;
        await for (final entry in dir.list(followLinks: false)) {
          final leaf = p.basename(entry.path);
          if (entry is File &&
              DraftAttachment._leaf.hasMatch(leaf) &&
              !live.contains(leaf)) {
            await entry.delete();
          }
        }
      } catch (_) {
        // Best effort. Another launch retries leftovers.
      }
    });
  }

  Future<XFile?> copy(String scope, XFile source) async {
    await _sweeps[scope];
    final dir = await _directory(scope);
    if (dir == null) return null;
    if (await source.length() > 100 * 1024 * 1024) {
      throw StateError('Draft attachment too large');
    }
    await dir.create(recursive: true);
    final ext = p.extension(source.path);
    final id = const Uuid().v4().replaceAll('-', '');
    final leaf = DraftAttachment._leaf.hasMatch('$id$ext') ? '$id$ext' : id;
    final path = p.join(dir.path, leaf);
    try {
      await source.saveTo(path);
      return _DraftFile(path, source.name, mimeType: source.mimeType);
    } catch (_) {
      await remove(scope, [leaf]);
      rethrow;
    }
  }

  Future<XFile> open(String scope, DraftAttachment item) async {
    if (item.temporary case final source?) return source;
    final dir = await _directory(scope);
    if (dir == null) throw StateError('Draft storage unavailable');
    if (!DraftAttachment._leaf.hasMatch(item.leaf ?? '')) {
      throw StateError('Invalid draft file');
    }
    final path = p.join(dir.path, item.leaf!);
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.file) {
      throw StateError('Draft file unavailable');
    }
    return _DraftFile(path, item.name, mimeType: item.mime);
  }

  Future<void> release(DraftAttachment item) async {
    if (!item.ownsTemporary || item.temporary == null) return;
    try {
      await File(item.temporary!.path).delete();
    } on FileSystemException {
      // The OS may already have reclaimed this temporary capture.
    }
  }

  Future<void> remove(String scope, Iterable<String> leaves) async {
    try {
      final dir = await _directory(scope);
      if (dir == null) return;
      for (final leaf in leaves) {
        if (!DraftAttachment._leaf.hasMatch(leaf)) continue;
        try {
          await File(p.join(dir.path, leaf)).delete();
        } on FileSystemException {
          // Already gone or retried at startup.
        }
      }
    } catch (_) {
      // Storage unavailable. Reconcile on the next launch.
    }
  }
}

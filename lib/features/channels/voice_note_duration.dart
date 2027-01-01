import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../shared/hosted/hosted_relay_auth.dart';
import '../../shared/http/app_http_client.dart';
import '../../shared/relay/app_lifecycle_provider.dart';
import '../../shared/relay/media_auth.dart';
import '../../shared/relay/relay_provider.dart';
import 'voice_note_recording.dart';

// No hosted retry wrapper: passive reads must never start account recovery.
final durationTransportProvider = Provider<http.Client>((ref) {
  final client = newAppHttpClient(HttpTraffic.media);
  ref.onDispose(client.close);
  return client;
});

// A change of community or signing identity discards both jobs and results.
final _queueProvider = Provider((ref) {
  final queue = _ProbeQueue(
    ref.watch(relayConfigProvider),
    ref.watch(hostedRelayAuthProvider),
    ref.watch(durationTransportProvider),
    ref.watch(voiceNotePlaybackCoordinatorProvider),
  );
  ref.listen(
    appForegroundProvider,
    (_, foreground) => queue.setForeground(foreground),
    fireImmediately: true,
  );
  ref.onDispose(queue.dispose);
  return queue;
});

final _path = RegExp(r'^/media/([a-f0-9]{64})\.(mp4|m4a)$');
final voiceNoteDurationProvider = FutureProvider.autoDispose
    .family<Duration?, String>((ref, url) async {
      final queue = ref.watch(_queueProvider);
      final uri = Uri.tryParse(url);
      final relay = Uri.tryParse(queue.config.baseUrl);
      if (uri == null ||
          relay == null ||
          uri.userInfo.isNotEmpty ||
          uri.host.isEmpty ||
          (uri.scheme != 'https' && uri.scheme != 'http') ||
          uri.scheme != relay.scheme ||
          uri.host != relay.host ||
          uri.port != relay.port) {
        return null;
      }
      final hash = _path.firstMatch(uri.path)?.group(1);
      if (hash == null) return null;
      return queue.lookup(ref, hash, relay.resolve(uri.path));
    }, retry: (_, _) => null);

class _Probe {
  _Probe(this.uri);
  final Uri uri;
  final result = Completer<Duration?>();
  final stop = Completer<void>();
  Timer? deadline;
  int listeners = 0;
  bool fullPrefix = false;

  void cancel() {
    deadline?.cancel();
    if (!stop.isCompleted) stop.complete();
    if (!result.isCompleted) result.complete(null);
  }
}

class _ProbeQueue {
  _ProbeQueue(this.config, this.auth, this.client, this.playback) {
    playback.busy.addListener(_availabilityChanged);
  }

  final RelayConfig config;
  final HostedRelayAuth auth;
  final http.Client client;
  final VoiceNotePlaybackCoordinator playback;
  final _jobs = <String, _Probe>{};
  // A cached null means a complete prefix contained no audio duration.
  final _cache = <String, Duration?>{};
  _Probe? _active;
  bool _foreground = false;
  bool get _available => _foreground && !playback.busy.value;
  late final _publicKey = _deriveKey(config.nsec);

  void setForeground(bool value) {
    _foreground = value;
    _availabilityChanged();
  }

  void _availabilityChanged() {
    if (!_available) {
      _active?.cancel();
    } else {
      // Let lifecycle listeners settle before a lock-induced pause releases Play.
      scheduleMicrotask(_drain);
    }
  }

  bool _running = false;

  Future<Duration?> lookup(Ref ref, String hash, Uri uri) {
    if (_cache.containsKey(hash)) return Future.value(_cache[hash]);
    if (_jobs.length >= 32 && !_jobs.containsKey(hash)) return Future.value();
    final job = _jobs.putIfAbsent(hash, () => _Probe(uri));
    job.listeners++;
    ref.onDispose(() {
      if (--job.listeners == 0 && identical(_jobs[hash], job)) {
        _jobs.remove(hash);
        job.cancel();
      }
    });
    scheduleMicrotask(_drain);
    return job.result.future;
  }

  void dispose() {
    playback.busy.removeListener(_availabilityChanged);
    for (final job in _jobs.values) {
      job.cancel();
    }
    _jobs.clear();
  }

  // One passive read at a time, including signing. Play bypasses this queue
  // and prevents any new probes while it owns the player.
  Future<void> _drain() async {
    if (_running) return;
    _running = true;
    try {
      while (_jobs.isNotEmpty && _available) {
        final entry = _jobs.entries.first;
        final job = entry.value;
        _active = job;
        Duration? duration;
        try {
          // Release the slot even if the transport is slow to observe abort.
          duration = await Future.any([
            _read(job),
            job.stop.future.then<Duration?>((_) => null),
          ]);
        } catch (_) {
          // Account failures need not implement Exception. Never retry here.
        } finally {
          _active = null;
        }
        if (!identical(_jobs[entry.key], job)) continue;
        _jobs.remove(entry.key);
        if (job.stop.isCompleted) continue;
        if (duration != null || job.fullPrefix) {
          if (_cache.length >= 128) _cache.remove(_cache.keys.first);
          _cache[entry.key] = duration;
        }
        job.result.complete(duration);
        job.cancel();
      }
    } finally {
      _running = false;
    }
  }

  Future<Duration?> _read(_Probe job) async {
    final publicKey = await _publicKey;
    if (job.stop.isCompleted || !_available) return null;
    if (config.nsec != null && publicKey == null) return null;
    final cached = auth.cachedHeaders(config, publicKey: publicKey);
    if (cached == null) return null;
    final uri = job.uri;
    final proof = await _proof(config, uri.toString(), publicKey);
    if (job.stop.isCompleted || !_available || proof == null) {
      return null;
    }
    const limit = 4096;
    final request =
        http.AbortableRequest('GET', uri, abortTrigger: job.stop.future)
          ..followRedirects = false
          ..headers.addAll(cached)
          ..headers.addAll(proof)
          ..headers['Range'] = 'bytes=0-${limit - 1}';
    job.deadline = Timer(const Duration(seconds: 8), () {
      noteHttpDeadline(request);
      job.cancel();
    });
    final response = await client.send(request);
    if (response.statusCode != 206 && response.statusCode != 200) {
      await response.stream.listen(null).cancel();
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      final remaining = limit - bytes.length;
      if (chunk.length >= remaining) {
        bytes.add(chunk.sublist(0, remaining));
        break;
      }
      bytes.add(chunk);
    }
    job.fullPrefix = bytes.length == limit;
    return _audioDuration(ByteData.sublistView(bytes.takeBytes()));
  }
}

Future<Map<String, String>?> _proof(
  RelayConfig config,
  String url,
  String? publicKey,
) async {
  if (config.nsec == null || config.nsec!.isEmpty) return const {};
  return Isolate.run(() {
    final headers = MediaGetAuthService(
      baseUrl: config.baseUrl,
      nsec: config.nsec,
      pubkey: publicKey,
    ).headersFor(url);
    return headers.isEmpty ? null : headers;
  });
}

Future<String?> _deriveKey(String? secret) async {
  if (secret == null || secret.isEmpty) return null;
  return Isolate.run(() => pubkeyFromNsec(secret));
}

// Descend only moov/trak/mdia. A container may extend past our prefix, but
// every field we use must be inside both its declared box and the bytes read.
typedef _Box = ({int type, int start, int end});

Iterable<_Box> _boxes(ByteData data, int offset, int end) sync* {
  while (offset + 8 <= end) {
    final size = data.getUint32(offset);
    if (size < 8) return;
    final next = offset + size;
    yield (
      type: data.getUint32(offset + 4),
      start: offset + 8,
      end: next < end ? next : end,
    );
    offset = next;
  }
}

Duration? _audioDuration(ByteData data) {
  // Older recordings have a silent video track longer than the audio.
  for (final movie in _boxes(data, 0, data.lengthInBytes)) {
    if (movie.type != 0x6d6f6f76) continue; // moov
    for (final track in _boxes(data, movie.start, movie.end)) {
      if (track.type != 0x7472616b) continue; // trak
      for (final media in _boxes(data, track.start, track.end)) {
        if (media.type != 0x6d646961) continue; // mdia
        var audio = false;
        Duration? duration;
        for (final box in _boxes(data, media.start, media.end)) {
          if (box.type == 0x68646c72 && box.start + 12 <= box.end) {
            audio = data.getUint32(box.start + 8) == 0x736f756e; // hdlr: soun
          } else if (box.type == 0x6d646864) {
            // mdhd
            duration = _trackDuration(data, box);
          }
        }
        if (audio) return duration;
      }
    }
  }
  return null;
}

Duration? _trackDuration(ByteData data, _Box box) {
  if (box.start == box.end) return null;
  final version = data.getUint8(box.start);
  if (version > 1 || box.end - box.start < (version == 1 ? 32 : 20)) {
    return null;
  }
  final scale = data.getUint32(box.start + (version == 1 ? 20 : 12));
  final ticks = version == 1
      ? data.getUint64(box.start + 24)
      : data.getUint32(box.start + 16);
  if (scale == 0 || ticks <= 0 || ticks > scale * 1800) return null;
  return Duration(milliseconds: (ticks * 1000 / scale).round());
}

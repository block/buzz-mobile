import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../shared/hosted/hosted_relay_auth.dart';
import '../../shared/http/app_http_client.dart';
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

  void cancel() {
    deadline?.cancel();
    if (!stop.isCompleted) stop.complete();
    if (!result.isCompleted) result.complete(null);
  }
}

class _ProbeQueue {
  _ProbeQueue(this.config, this.auth, this.client, this.playback) {
    playback.busy.addListener(_drain);
  }

  final RelayConfig config;
  final HostedRelayAuth auth;
  final http.Client client;
  final VoiceNotePlaybackCoordinator playback;
  final _jobs = <String, _Probe>{};
  final _cache = <String, Duration>{};
  bool _running = false;

  Future<Duration?> lookup(Ref ref, String hash, Uri uri) {
    final hit = _cache[hash];
    if (hit != null) return Future.value(hit);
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
    playback.busy.removeListener(_drain);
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
      while (_jobs.isNotEmpty && !playback.busy.value) {
        final entry = _jobs.entries.first;
        final job = entry.value;
        Duration? duration;
        try {
          // Release the slot even if the transport is slow to observe abort.
          duration = await Future.any([
            _read(job),
            job.stop.future.then<Duration?>((_) => null),
          ]);
        } catch (_) {
          // Account failures need not implement Exception. Never retry here.
        }
        if (!identical(_jobs[entry.key], job)) continue;
        _jobs.remove(entry.key);
        if (job.stop.isCompleted) continue;
        if (duration != null) {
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
    final cached = auth.cachedHeaders(config);
    if (cached == null) return null;
    final uri = job.uri;
    final proof = await _proof(config, uri.toString());
    if (job.stop.isCompleted || playback.busy.value || proof == null) {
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
    return _movieDuration(ByteData.sublistView(bytes.takeBytes()));
  }
}

Future<Map<String, String>?> _proof(RelayConfig config, String url) async {
  if (config.nsec == null || config.nsec!.isEmpty) return const {};
  return Isolate.run(() {
    final headers = MediaGetAuthService(
      baseUrl: config.baseUrl,
      nsec: config.nsec,
    ).headersFor(url);
    return headers.isEmpty ? null : headers;
  });
}

Duration? _movieDuration(ByteData data) {
  var end = data.lengthInBytes;
  var inMovie = false;
  for (var offset = 0; offset + 8 <= end;) {
    final size = data.getUint32(offset);
    final type = data.getUint32(offset + 4);
    if (size < 8) return null;
    if (!inMovie && type == 0x6d6f6f76) {
      // moov
      inMovie = true;
      if (offset + size < end) end = offset + size;
      offset += 8;
      continue;
    }
    if (inMovie && type == 0x6d766864) {
      // mvhd
      if (offset + 9 > end) return null;
      final version = data.getUint8(offset + 8);
      if (version > 1) return null;
      final requiredSize = version == 1 ? 40 : 28;
      if (size < requiredSize || offset + requiredSize > end) return null;
      final scale = data.getUint32(offset + (version == 1 ? 28 : 20));
      final ticks = version == 1
          ? data.getUint64(offset + 32)
          : data.getUint32(offset + 24);
      if (scale == 0 || ticks <= 0 || ticks > scale * 1800) return null;
      return Duration(milliseconds: (ticks * 1000 / scale).round());
    }
    offset += size;
  }
  return null;
}

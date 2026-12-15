part of 'channels_provider.dart';

const _maxAnsweredMessages = 1000;

class _ThreadInterest {
  String? scope;
  String? pubkey;
  final answeredAt = <String, int>{};
  bool participatedChanged = false;
  bool authoredChanged = false;
  bool answersChanged = false;
  bool flushPending = false;
  bool publishReplies = false;

  String get answerKey => 'buzz-thread-answers.v1:$scope';
}

extension ChannelThreadInterest on ChannelsNotifier {
  bool hasRepliedToMessage(String id, String? pubkey) =>
      pubkey != null &&
      _threadInterest.pubkey == pubkey.toLowerCase() &&
      _threadInterest.answeredAt.containsKey(id);

  bool isAnsweredMention(NostrEvent event, String? viewer) =>
      viewer != null &&
      hasRepliedToMessage(event.id, viewer) &&
      isHighPriorityEvent(event.tags, viewer);

  void _loadThreadInterestStores(String pubkey, String relayBaseUrl) {
    final scope = channelDirectoryScope(relayBaseUrl, pubkey);
    final interest = _threadInterest;
    if (interest.scope == scope) return;
    interest.flushPending = false;
    interest.publishReplies = false;
    interest.scope = scope;
    interest.pubkey = pubkey;
    interest.answeredAt.clear();
    interest.participatedChanged = false;
    interest.authoredChanged = false;
    interest.answersChanged = false;
    _participatedRootIds = {};
    _authoredRootIds = {};
    try {
      final prefs = _lifecycleRef.read(savedPrefsProvider);
      _participatedRootIds = _readRootIdSet(
        prefs.getString('$_participatedRootIdsPrefix:$pubkey'),
      );
      _authoredRootIds = _readRootIdSet(
        prefs.getString('$_authoredRootIdsPrefix:$pubkey'),
      );
      final saved = prefs.getString(interest.answerKey);
      if (saved == null) return;
      final decoded = jsonDecode(saved);
      if (decoded is Map<String, dynamic>) {
        for (final entry in decoded.entries.take(_maxAnsweredMessages)) {
          if (entry.value case final int at) {
            interest.answeredAt[entry.key] = at;
          }
        }
      }
    } catch (_) {
      // Missing or damaged local data can be rebuilt from channel history.
    }
  }

  bool _addSelfThreadInterest(NostrEvent event) {
    final interest = _threadInterest;
    final thread = event.threadReference;
    final parent = thread.parentId;
    if (parent == null) {
      if (!_authoredRootIds.add(event.id)) return false;
      interest.authoredChanged = true;
      return true;
    }
    final joined = _participatedRootIds.add(thread.rootId ?? parent);
    if (joined) interest.participatedChanged = true;
    // Participation in an outer thread cannot answer an unseen opener.
    final answers = interest.answeredAt;
    if (answers.containsKey(parent)) return joined;
    if (answers.length >= _maxAnsweredMessages) {
      final oldest = answers.entries.reduce(
        (a, b) => a.value <= b.value ? a : b,
      );
      if (event.createdAt <= oldest.value) return joined;
      answers.remove(oldest.key);
      // The saved map contains only ids and times. Only a channel retaining
      // that message can have cached unread state for the evicted answer.
      for (final channel in _observedUnreadEventsByChannel.entries) {
        if (channel.value.containsKey(oldest.key)) {
          _observedUnreadRevisions.touch(channel.key);
        }
      }
    }
    answers[parent] = event.createdAt;
    interest.answersChanged = true;
    final channelId = event.channelId;
    if (channelId != null) {
      interest.publishReplies = true;
      _observedUnreadRevisions.touch(channelId);
    }
    return true;
  }

  // Admit incoming replies immediately, but persist the whole live flush once.
  void _scheduleThreadInterestWrite(String pubkey) {
    final interest = _threadInterest;
    if (interest.flushPending) return;
    interest.flushPending = true;
    final scope = interest.scope;
    final owner = _lifecycleRef;
    scheduleMicrotask(() {
      if (!owner.mounted || scope != interest.scope) return;
      interest.flushPending = false;
      final publish = interest.publishReplies;
      _writeThreadInterestStores(pubkey);
      if (publish) _publishUnreadCatchUp(const {});
    });
  }

  void _writeThreadInterestStores(String pubkey) {
    final interest = _threadInterest;
    if (interest.pubkey != pubkey.toLowerCase()) return;
    interest.publishReplies = false;
    final answers = interest.answeredAt;
    try {
      final prefs = _lifecycleRef.read(savedPrefsProvider);
      if (interest.participatedChanged) {
        prefs.setString(
          '$_participatedRootIdsPrefix:${interest.pubkey}',
          _encodeRootIdSet(_participatedRootIds),
        );
        interest.participatedChanged = false;
      }
      if (interest.authoredChanged) {
        prefs.setString(
          '$_authoredRootIdsPrefix:${interest.pubkey}',
          _encodeRootIdSet(_authoredRootIds),
        );
        interest.authoredChanged = false;
      }
      if (interest.answersChanged) {
        prefs.setString(interest.answerKey, jsonEncode(answers));
        interest.answersChanged = false;
      }
    } catch (_) {
      // In-memory interest still works if preferences are unavailable.
    }
  }
}

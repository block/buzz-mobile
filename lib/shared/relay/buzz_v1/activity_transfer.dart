part of 'activity_provider.dart';

extension _ActivityTransfer on _ActivityBinding {
  // The hosted client calls this after obtaining credentials, immediately
  // before handing the request to HTTP.
  bool get canPost => canTransfer && _carry?.allowDispatch() == true;

  bool get canTransfer =>
      sending && !_absent && _fresh && _store!.canSend && settled();

  /// The caller persists the plan and decides when to retry unknown outcomes.
  Future<List<IntentOutcome>> transfer(
    List<ReadIntent> intents, {
    bool refresh = true,
  }) async {
    final carry = _carry;
    if (!_posting && canTransfer) {
      _posting = true;
      final store = _store!;
      try {
        final result = await _signals.write(
          intents,
          store,
          _client!.readState,
          () => !_closed && _signalAuthor != null && identical(store, _store),
        );
        if (refresh &&
            !_closed &&
            result.outcomes.contains(IntentOutcome.applied)) {
          unawaited(sync());
        }
        return result.outcomes;
      } on BuzzV1Exception catch (error) {
        if (!_closed) _store!.requestFailed(error);
      } on Object catch (error) {
        debugPrint('Activity transfer failed: ${error.runtimeType}');
      } finally {
        _posting = false;
      }
    }
    carry?.transferFailed();
    return List.filled(intents.length, IntentOutcome.unknown);
  }
}

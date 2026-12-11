part of 'hosted_flow.dart';

const _verifyPath = '/v1/buzz/nostr-identities/verify';

/// Definitive rejection of binding an account's chosen key, valid only for
/// the attempt that observed it.
typedef _RejectedBinding = ({
  String subject,
  String pubkey,
  int generation,
  String? reason,
});

/// Verify refused the chosen key: for good (409 `pubkey_retired`, such as a
/// key unpaired on the web), or for now (409 `pubkey_already_bound`).
enum _BindingFailure { refused, alreadyBound }

/// A conflict that may clear later: a key bound to another account, an insert
/// race or a recovery that is not eligible yet. It sets nothing aside.
const _alreadyBoundReason = 'pubkey_already_bound';

/// The only verify conflict that retires the submitted key for good.
const _refusedKeyReason = 'pubkey_retired';

/// Recovery when binding the chosen key was definitively rejected.
extension HostedFlowIdentityRecovery on HostedFlow {
  bool get canChooseDifferentIdentity {
    final rejected = _rejectedBinding;
    // A paired transfer pins its key, so there is no other identity to choose.
    return _pairedPubkey == null &&
        stage == HostedFlowStage.blocked &&
        (problem == HostedFlowProblem.requestRejected ||
            problem == HostedFlowProblem.identityRefused ||
            problem == HostedFlowProblem.identityAlreadyBound ||
            canRepairIdentity) &&
        rejected != null &&
        rejected.generation == _generation &&
        rejected.subject == account.account?.subject;
  }

  /// Release this account's copy of the rejected key (kept elsewhere) and
  /// return to identity choice.
  Future<void> chooseDifferentIdentity() {
    final rejected = _rejectedBinding;
    if (!canChooseDifferentIdentity || rejected == null) return Future.value();
    final shown = problem;
    final repair = canRepairIdentity ? _repair : null;
    final retryAfter = repairRetryAfterSeconds;
    final waitCode = repairWaitCode;
    _rememberRepairDecline();
    final generation = _nextGeneration();
    _set(HostedFlowStage.working);
    return _enqueue(() async {
      var released = false;
      try {
        if (repair != null && rejected.reason == _refusedKeyReason) {
          // Only a lasting verify refusal can set a repairable key aside.
          // A temporary conflict or an eligibility throttle is not a refusal.
          await identity.recordRefused(
            rejected.pubkey,
            subject: rejected.subject,
          );
        }
        released = await identity.releaseRejected(
          rejected.pubkey,
          subject: rejected.subject,
          isCurrent: _isCurrent(generation),
        );
      } catch (_) {
        if (_disposed ||
            generation != _generation ||
            account.account?.subject != rejected.subject) {
          rethrow;
        }
      }
      if (_disposed || generation != _generation) return;
      if (released) return _continue(generation);
      // The rejection still stands, so the choice can be made again.
      _repair = repair?.withoutAction();
      repairRetryAfterSeconds = retryAfter;
      repairWaitCode = waitCode;
      _rejectedBinding = (
        subject: rejected.subject,
        pubkey: rejected.pubkey,
        generation: generation,
        reason: rejected.reason,
      );
      _set(HostedFlowStage.blocked, shown);
    });
  }

  Future<String> _verifyBinding({
    required String subject,
    required String challengeId,
    required String nonce,
    required String signedPayload,
  }) async {
    if (account.account?.subject != subject) {
      throw AccountFailure.differentAccount;
    }
    final body = {
      'challenge_id': challengeId,
      'nonce': nonce,
      'signed_payload': signedPayload,
    };
    final response = _repair?.subject == subject && _repair?.actionId != null
        ? await account.verifyIdentityAction(body, expectedSubject: subject)
        : await account.post(_verifyPath, body);
    if (account.account?.subject != subject) {
      throw AccountFailure.differentAccount;
    }
    final bound = response['identity'];
    if (response['error'] != null ||
        bound is! Map ||
        bound['pubkey_hex'] is! String) {
      throw AccountFailure.invalidResponse;
    }
    final pubkey = bound['pubkey_hex'] as String;
    identityBound(subject, pubkey);
    return pubkey;
  }

  /// Run [bind], recording only a definitive 4xx on verify for this attempt,
  /// account and key as evidence against it.
  Future<T> _observeBinding<T>(
    String subject,
    String pubkey,
    int generation,
    Future<T> Function() bind,
  ) async {
    account.lastRejectedRequest = null;
    try {
      return await bind();
    } on AccountFailure catch (failure, stackTrace) {
      final rejection = account.lastRejectedRequest;
      if ((failure == AccountFailure.denied ||
              failure == AccountFailure.rejected) &&
          rejection?.path == _verifyPath &&
          (rejection?.status == 403 ||
              (rejection?.status == 409 &&
                  const {
                    _refusedKeyReason,
                    _alreadyBoundReason,
                  }.contains(rejection?.reason))) &&
          account.account?.subject == subject &&
          _isCurrent(generation)() &&
          _target is! NostrBindDeepLink) {
        final context = _RepairProbeContext(this, generation, subject, pubkey);
        throw _RepairProbe(() async {
          final result = await account.repairEligibility(
            pubkey,
            expectedSubject: subject,
          );
          await _enqueue(() async {
            if (!context.current(this)) {
              // Discard the repair offer, not the current attempt's completion.
              // A newer generation/screen already owns its own presentation.
              if (!_isCurrent(generation)() ||
                  stage != HostedFlowStage.working) {
                return;
              }
              _repair = null;
              _rejectedBinding = null;
              if (!context.sameSession(this)) {
                throw AccountFailure.differentAccount;
              }
              Error.throwWithStackTrace(failure, stackTrace);
            }
            account.lastRejectedRequest = rejection;
            if (result.offered) {
              if (_pairedPubkey == null && rejection?.status == 409) {
                _rejectedBinding = (
                  subject: subject,
                  pubkey: pubkey,
                  generation: generation,
                  reason: rejection?.reason,
                );
              }
              _presentRepair(result, subject, pubkey);
              return;
            }
            _repair = null;
            _rememberUnavailable(context, subject, pubkey);
            await _refuseBinding(
              failure,
              stackTrace,
              subject,
              pubkey,
              generation,
              rejection,
            );
          });
        });
      }
      return await _refuseBinding(
        failure,
        stackTrace,
        subject,
        pubkey,
        generation,
        rejection,
      );
    }
  }

  Future<Never> _refuseBinding(
    AccountFailure failure,
    StackTrace stackTrace,
    String subject,
    String pubkey,
    int generation,
    ({String path, int status, String? reason})? rejection,
  ) async {
    if (failure == AccountFailure.rejected &&
        rejection?.path == _verifyPath &&
        account.account?.subject == subject &&
        _isCurrent(generation)()) {
      _rejectedBinding = (
        subject: subject,
        pubkey: pubkey,
        generation: generation,
        reason: rejection?.reason,
      );
      // A paired transfer pins its key and has no alternative to offer.
      final conflict = _pairedPubkey == null && rejection?.status == 409;
      if (conflict && rejection?.reason == _alreadyBoundReason) {
        throw _BindingFailure.alreadyBound;
      }
      if (conflict && rejection?.reason == _refusedKeyReason) {
        // Persist the definitive refusal before any release, preserving it
        // across a restart after a replacement is selected.
        try {
          await identity.recordRefused(pubkey, subject: subject);
        } on AccountIdentityFailure {
          Error.throwWithStackTrace(failure, stackTrace);
        }
        throw _BindingFailure.refused;
      }
    }
    Error.throwWithStackTrace(failure, stackTrace);
  }
}

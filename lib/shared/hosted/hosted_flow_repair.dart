part of 'hosted_flow.dart';

class _RepairPresented {
  const _RepairPresented();
}

class _IdentityRepair {
  const _IdentityRepair(this.subject, this.pubkey, [this.actionId]);
  final String subject;
  final String pubkey;
  final String? actionId;
  _IdentityRepair withoutAction() => _IdentityRepair(subject, pubkey);
}

/// Repair never releases a key or marks it refused. Only an explicit tap starts
/// a fresh, purpose-bound login; eligibility alone is not authorization.
extension HostedFlowRepair on HostedFlow {
  Future<void> _completeReconnect(int generation) async {
    await browser.clearIntent();
    if (!_isCurrent(generation)()) return;
    // Completion listeners use this flag to resume the saved relay session.
    _set(HostedFlowStage.complete);
    reconnecting = false;
  }

  Future<void> _continueAfterLogin(int generation) async {
    if (!reconnecting || _repair != null) {
      await _continue(generation);
      return;
    }
    // Reauthentication alone cannot repair an unpaired device key. Check only
    // its binding here; ordinary reconnect still avoids enrollment/discovery.
    try {
      final subject = account.account?.subject;
      if (subject != null) {
        final saved = await store.forSubject(subject).read();
        if (!_isCurrent(generation)()) return;
        if (saved != null) {
          final current = await account.currentIdentity();
          if (!_isCurrent(generation)()) return;
          if (current['identity'] == null &&
              await _offerRepair(subject, saved.pubkey, generation)) {
            return;
          }
        }
      }
    } catch (_) {
      // This probe is advisory, not a second sign-in gate. A successful login
      // still resumes the existing relay session if local storage or a probe
      // is temporarily unavailable; no repair is attempted without eligibility.
    }
    if (!_isCurrent(generation)()) return;
    await _completeReconnect(generation);
  }

  bool get canRepairIdentity =>
      stage == HostedFlowStage.blocked &&
      _repair != null &&
      _repair!.subject == account.account?.subject &&
      const {
        HostedFlowProblem.repairConfirmation,
        HostedFlowProblem.repairWaiting,
        HostedFlowProblem.repairRestart,
      }.contains(problem);

  Future<bool> _offerRepair(
    String subject,
    String pubkey,
    int generation,
  ) async {
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(pubkey)) {
      throw AccountFailure.invalidResponse;
    }
    try {
      final response = await account.post(
        '/v1/buzz/nostr-identities/repair-eligibility',
        {'pubkey_hex': pubkey},
        expectedSubject: subject,
      );
      if (!_isCurrent(generation)() || account.account?.subject != subject) {
        throw AccountFailure.differentAccount;
      }
      if (response['state'] != 'eligible') {
        throw AccountFailure.invalidResponse;
      }
      _repair = _IdentityRepair(subject, pubkey);
      repairRetryAfterSeconds = null;
      repairWaitCode = null;
      _set(HostedFlowStage.blocked, HostedFlowProblem.repairConfirmation);
      return true;
    } on AccountFailure catch (failure) {
      if (!_isCurrent(generation)() || account.account?.subject != subject) {
        rethrow;
      }
      if (failure == AccountFailure.rateLimited) {
        final detail = account.lastIdentityActionFailure;
        _repair = _IdentityRepair(subject, pubkey);
        repairRetryAfterSeconds = detail?.retryAfterSeconds;
        repairWaitCode = detail?.code;
        _set(HostedFlowStage.blocked, HostedFlowProblem.repairWaiting);
        return true;
      }
      if (failure == AccountFailure.rejected &&
          account.lastRejectedRequest?.path ==
              '/v1/buzz/nostr-identities/repair-eligibility' &&
          account.lastRejectedRequest?.status == 404) {
        _repair = null;
        return false;
      }
      rethrow;
    }
  }

  /// Re-check after a wait; a second tap is required to confirm when eligible.
  Future<void> repairIdentity() {
    final repair = _repair;
    if (!canRepairIdentity || repair == null) return Future.value();
    final waiting = problem == HostedFlowProblem.repairWaiting;
    final generation = _generation;
    _set(HostedFlowStage.working);
    return _enqueue(() async {
      if (!await _offerRepair(repair.subject, repair.pubkey, generation)) {
        _set(HostedFlowStage.blocked, HostedFlowProblem.denied);
        return;
      }
      if (waiting || problem == HostedFlowProblem.repairWaiting) return;
      _set(HostedFlowStage.working);
      final response = await account.post(
        '/v1/buzz/nostr-identities/actions/start',
        {'purpose': 'REPAIR', 'pubkey_hex': repair.pubkey},
        expectedSubject: repair.subject,
      );
      if (!_isCurrent(generation)()) return;
      if (account.account?.subject != repair.subject) {
        throw AccountFailure.differentAccount;
      }
      final actionId = response['action_id'];
      if (actionId is! String ||
          !RegExp(
            r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
          ).hasMatch(actionId) ||
          response['purpose'] != 'REPAIR' ||
          response['state'] != 'login_required' ||
          response['pubkey_hex'] != repair.pubkey) {
        throw AccountFailure.invalidResponse;
      }
      _repair = _IdentityRepair(repair.subject, repair.pubkey, actionId);
      _set(HostedFlowStage.signIn);
      await browser.start({
        ...(reconnecting
            ? {'type': 'reconnect'}
            : _target == null
            ? _accountIntent
            : _intent(_target!)),
        'repair_subject': repair.subject,
        'repair_pubkey': repair.pubkey,
        'repair_action_id': actionId,
      }, nostrIdentityActionId: actionId);
    });
  }

  Future<void> _restoreRepair(
    Map<String, String> intent,
    int generation,
  ) async {
    final actionId = intent['repair_action_id'];
    if (actionId == null) return;
    final subject = intent['repair_subject'];
    final pubkey = intent['repair_pubkey'];
    if (subject == null ||
        subject != account.account?.subject ||
        pubkey == null) {
      throw AccountFailure.differentAccount;
    }
    final saved = await store.forSubject(subject).read();
    if (!_isCurrent(generation)()) return;
    if (saved?.pubkey != pubkey) throw AccountIdentityFailure.mismatch;
    _repair = _IdentityRepair(subject, pubkey, actionId);
    await _validateRepair(_repair!, generation);
  }

  Future<void> _validateRepair(_IdentityRepair repair, int generation) async {
    final Map<String, dynamic> response;
    try {
      response = await account.post(
        '/v1/buzz/nostr-identities/actions/status',
        {'action_id': repair.actionId},
        expectedSubject: repair.subject,
      );
    } on AccountFailure catch (failure) {
      if (failure == AccountFailure.rejected &&
          account.lastRejectedRequest?.status == 404) {
        throw AccountFailure.identityActionRequired;
      }
      rethrow;
    }
    if (!_isCurrent(generation)()) return;
    if (response['state'] != 'verified' ||
        response['purpose'] != 'REPAIR' ||
        response['pubkey_hex'] != repair.pubkey ||
        response['action_id'] != repair.actionId) {
      throw AccountFailure.identityActionRequired;
    }
  }
}

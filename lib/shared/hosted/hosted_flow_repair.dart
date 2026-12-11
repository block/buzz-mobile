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

/// In-memory offer suppression, scoped to a verified account session and key.
/// A sign-out/account switch changes the epoch even if the same subject returns.
class _RepairOffers {
  int? _session;
  int revision = 0;
  final _hidden = <({String subject, String pubkey})>{};

  void _sync(int session) {
    if (_session == session) return;
    _session = session;
    clear();
  }

  bool hides(int session, String subject, String pubkey) {
    _sync(session);
    return _hidden.contains((subject: subject, pubkey: pubkey));
  }

  void hide(int session, String subject, String pubkey) {
    _sync(session);
    _hidden.add((subject: subject, pubkey: pubkey));
  }

  void bound(int session, String subject, String pubkey) {
    _sync(session);
    _hidden.remove((subject: subject, pubkey: pubkey));
    revision++;
  }

  void clear() {
    _hidden.clear();
    revision++;
  }
}

/// Repair never releases a key or marks it refused. Only an explicit tap starts
/// a fresh, purpose-bound login; eligibility alone is not authorization.
extension HostedFlowRepair on HostedFlow {
  /// An explicit retry permits advisory discovery again, without starting it.
  void retryRepairOffers() => _repairOffers.clear();

  /// A completed binding or successful foreground assertion is positive proof
  /// that a prior decline/unavailable result no longer describes this key.
  void identityBound(String subject, String pubkey) {
    if (account.account?.subject == subject) {
      _repairOffers.bound(account.sessionChanges.value, subject, pubkey);
    }
  }

  void _rememberRepairDecline() {
    final repair = _repair;
    if (repair != null && repair.subject == account.account?.subject) {
      _repairOffers.hide(
        account.sessionChanges.value,
        repair.subject,
        repair.pubkey,
      );
    }
  }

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
    await _completeReconnect(generation);
  }

  /// Called only by foreground relay auth after its existing binding read.
  /// Do not interrupt another setup flow or block relay recovery on a probe.
  Future<void> offerReconnectRepair(String subject, String pubkey) {
    if (_disposed ||
        account.account?.subject != subject ||
        (stage != HostedFlowStage.idle && stage != HostedFlowStage.complete) ||
        _repairOffers.hides(account.sessionChanges.value, subject, pubkey)) {
      return Future.value();
    }
    final generation = _generation;
    final session = account.sessionChanges.value;
    return _enqueue(() async {
      if (session != account.sessionChanges.value ||
          _repairOffers.hides(session, subject, pubkey) ||
          (stage != HostedFlowStage.idle &&
              stage != HostedFlowStage.complete)) {
        return;
      }
      try {
        final saved = await store.forSubject(subject).read();
        if (!_isCurrent(generation)() ||
            account.account?.subject != subject ||
            session != account.sessionChanges.value ||
            saved?.pubkey != pubkey) {
          return;
        }
        if (await _offerRepair(subject, pubkey, generation)) {
          reconnecting = true;
          accountOnly = true;
          _target = null;
        }
      } catch (_) {
        // The relay's denial banner remains usable if repair is unavailable.
        if (_isCurrent(generation)()) _repair = null;
      }
    });
  }

  Future<void> _repairUnavailable(int generation) async {
    final rejected = _rejectedBinding;
    if (rejected?.generation == generation &&
        rejected?.subject == account.account?.subject) {
      if (rejected!.reason == _refusedKeyReason) {
        await identity.recordRefused(
          rejected.pubkey,
          subject: rejected.subject,
        );
        if (!_isCurrent(generation)()) return;
        throw _BindingFailure.refused;
      }
      if (rejected.reason == _alreadyBoundReason) {
        throw _BindingFailure.alreadyBound;
      }
    }
    throw AccountFailure.denied;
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
    final session = account.sessionChanges.value;
    final offerRevision = _repairOffers.revision;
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
        if (session == account.sessionChanges.value &&
            offerRevision == _repairOffers.revision) {
          _repairOffers.hide(session, subject, pubkey);
        }
        return false;
      }
      rethrow;
    }
  }

  /// Re-check after a wait; a second tap is required to confirm when eligible.
  Future<void> repairIdentity() {
    final repair = _repair;
    if (!canRepairIdentity || repair == null) return Future.value();
    retryRepairOffers();
    final waiting = problem == HostedFlowProblem.repairWaiting;
    final generation = _generation;
    _set(HostedFlowStage.working);
    return _enqueue(() async {
      if (waiting) {
        if (!await _offerRepair(repair.subject, repair.pubkey, generation)) {
          await _repairUnavailable(generation);
        }
        return;
      }
      _set(HostedFlowStage.working);
      final Map<String, dynamic> response;
      try {
        response = await account.post(
          '/v1/buzz/nostr-identities/actions/start',
          {'purpose': 'REPAIR', 'pubkey_hex': repair.pubkey},
          expectedSubject: repair.subject,
        );
      } on AccountFailure catch (failure) {
        if (!_isCurrent(generation)() ||
            account.account?.subject != repair.subject) {
          rethrow;
        }
        if (failure == AccountFailure.rejected &&
            account.lastRejectedRequest?.status == 404) {
          _repair = null;
          await _repairUnavailable(generation);
        }
        rethrow;
      }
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
    final saved = await store.forSubject(repair.subject).read();
    if (!_isCurrent(generation)()) return;
    if (account.account?.subject != repair.subject) {
      throw AccountFailure.differentAccount;
    }
    if (saved?.pubkey != repair.pubkey) throw AccountIdentityFailure.mismatch;
  }
}

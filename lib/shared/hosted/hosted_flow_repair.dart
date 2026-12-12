part of 'hosted_flow.dart';

/// Continue a read-only probe after releasing the flow queue. Its result may
/// re-enter the queue, but never holds up a new login, Retry or account action.
class _RepairProbe {
  const _RepairProbe(this.run);
  final Future<void> Function() run;
}

typedef _RepairRelay = ({bool secure, String host, int port});
typedef _RepairProbeKey = ({String subject, String pubkey, int session});

_RepairRelay? _repairRelay(String? value) =>
    value == null ? null : relayIdentity(value);

class _RepairProbeContext {
  _RepairProbeContext(
    HostedFlow flow,
    this.generation,
    this.subject,
    this.pubkey, {
    this.pinRelay = false,
  }) : epoch = flow.account.sessionChanges.value,
       stage = flow.stage,
       relay = pinRelay ? _repairRelay(flow.activeRelay?.call()) : null {
    flow._repairOffers._sync(epoch);
    revision = flow._repairOffers.revision;
    bindingRevision = flow._repairOffers.bindingRevision(subject, pubkey);
  }
  final int generation;
  final String subject;
  final String pubkey;
  final int epoch;
  final HostedFlowStage stage;
  final bool pinRelay;
  final _RepairRelay? relay;
  late final int revision;
  late final int bindingRevision;

  bool sameSession(HostedFlow flow) =>
      flow.account.account?.subject == subject &&
      epoch == flow.account.sessionChanges.value;

  bool validAnswer(HostedFlow flow) =>
      !flow._disposed &&
      sameSession(flow) &&
      revision == flow._repairOffers.revision &&
      bindingRevision == flow._repairOffers.bindingRevision(subject, pubkey);

  bool current(HostedFlow flow) =>
      flow._isCurrent(generation)() &&
      validAnswer(flow) &&
      stage == flow.stage &&
      (!pinRelay || relay == _repairRelay(flow.activeRelay?.call()));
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
  final pending = <_RepairProbeKey, Future<IdentityRepairEligibility>>{};
  final _bindings = <({String subject, String pubkey}), int>{};

  int bindingRevision(String subject, String pubkey) =>
      _bindings[(subject: subject, pubkey: pubkey)] ?? 0;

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
    final key = (subject: subject, pubkey: pubkey);
    _hidden.remove(key);
    pending.remove((subject: subject, pubkey: pubkey, session: session));
    _bindings[key] = (_bindings[key] ?? 0) + 1;
  }

  void clear() {
    _hidden.clear();
    pending.clear();
    _bindings.clear();
    revision++;
  }
}

/// Repair never releases a key or marks it refused. Only an explicit tap starts
/// a fresh, purpose-bound login; eligibility alone is not authorization.
extension HostedFlowRepair on HostedFlow {
  /// An explicit retry permits advisory discovery again, without starting it.
  void retryRepairOffers() => _repairOffers.clear();

  /// Switching community is not a user decline. A passive automatic offer is
  /// owned by its relay only until the user starts an account-level action.
  void activeRelayChanged(String? relay) {
    final offeredFor = _automaticOfferRelay;
    if (_disposed || offeredFor == null || offeredFor == _repairRelay(relay)) {
      return;
    }
    _automaticOfferRelay = null;
    if (stage != HostedFlowStage.blocked) return;
    _abandon();
    _set(HostedFlowStage.idle);
  }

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
  Future<void> offerReconnectRepair(
    String subject,
    String pubkey,
    String relay,
  ) {
    final identity = relayIdentity(relay);
    if (_disposed ||
        account.account?.subject != subject ||
        _repairRelay(activeRelay?.call()) != identity ||
        (stage != HostedFlowStage.idle && stage != HostedFlowStage.complete) ||
        _repairOffers.hides(account.sessionChanges.value, subject, pubkey)) {
      return Future.value();
    }
    final context = _RepairProbeContext(
      this,
      _generation,
      subject,
      pubkey,
      pinRelay: true,
    );
    return () async {
      try {
        final saved = await store.forSubject(subject).read();
        if (!context.current(this) ||
            saved?.pubkey != pubkey ||
            _repairOffers.hides(context.epoch, subject, pubkey)) {
          return;
        }
        final result = await _sharedEligibility(context, subject, pubkey);
        // Eligibility is account/key data even if its community went away.
        // Only presentation, not negative caching, is pinned to the relay.
        if (!result.offered) {
          _rememberUnavailable(context, subject, pubkey);
          return;
        }
        await _enqueue(() async {
          // Reads stay independent, but presentation shares the mutation queue
          // with passive restores so neither can overwrite the other's state.
          if (!context.current(this)) return;
          _nextGeneration();
          _clearCommunityBatch();
          _pairedPubkey = null;
          pairedSensitiveActionPolicy = null;
          _rejectedBinding = null;
          reconnecting = true;
          accountOnly = true;
          _target = null;
          _presentRepair(result, subject, pubkey, automaticRelay: identity);
        });
      } catch (_) {
        _rememberUnavailable(context, subject, pubkey);
      }
    }();
  }

  Future<IdentityRepairEligibility> _sharedEligibility(
    _RepairProbeContext context,
    String subject,
    String pubkey,
  ) {
    final key = (subject: subject, pubkey: pubkey, session: context.epoch);
    final existing = _repairOffers.pending[key];
    if (existing != null) return existing;
    late final Future<IdentityRepairEligibility> pending;
    // Install the shared read before invoking the transport. Retry/binding
    // resets can then retire it without an old completion removing its replacement.
    pending =
        Future<IdentityRepairEligibility>.microtask(
          () => account.repairEligibility(pubkey, expectedSubject: subject),
        ).whenComplete(() {
          if (identical(_repairOffers.pending[key], pending)) {
            _repairOffers.pending.remove(key);
          }
        });
    _repairOffers.pending[key] = pending;
    return pending;
  }

  void _rememberUnavailable(
    _RepairProbeContext context,
    String subject,
    String pubkey,
  ) {
    if (context.validAnswer(this)) {
      _repairOffers.hide(context.epoch, subject, pubkey);
    }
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

  bool _presentRepair(
    IdentityRepairEligibility result,
    String subject,
    String pubkey, {
    _RepairRelay? automaticRelay,
  }) {
    if (!result.offered) {
      return false;
    }
    _automaticOfferRelay = automaticRelay;
    _repair = _IdentityRepair(subject, pubkey);
    repairRetryAfterSeconds = result.retryAfterSeconds;
    repairWaitCode = result.code;
    _set(
      HostedFlowStage.blocked,
      result.state == IdentityRepairEligibilityState.waiting
          ? HostedFlowProblem.repairWaiting
          : HostedFlowProblem.repairConfirmation,
    );
    return true;
  }

  _RepairProbe _recheckRepair(_IdentityRepair repair, int generation) {
    final context = _RepairProbeContext(
      this,
      generation,
      repair.subject,
      repair.pubkey,
    );
    return _RepairProbe(() async {
      final result = await account.repairEligibility(
        repair.pubkey,
        expectedSubject: repair.subject,
      );
      await _enqueue(() async {
        if (!context.current(this)) {
          // A superseded read must not leave this explicit action spinning.
          if (_isCurrent(generation)() && stage == HostedFlowStage.working) {
            _repair = null;
            _rejectedBinding = null;
            throw AccountFailure.unavailable;
          }
          return;
        }
        if (result.state == IdentityRepairEligibilityState.failed) {
          // A transient check is not a definitive answer about this key.
          throw AccountFailure.unavailable;
        }
        if (!_presentRepair(result, repair.subject, repair.pubkey)) {
          _repair = null;
          _rememberUnavailable(context, repair.subject, repair.pubkey);
          await _repairUnavailable(generation);
        }
      });
    });
  }

  /// Retry the existing repair, not an ordinary account reconnect. A known
  /// action goes through status/challenge again; without one, eligibility is
  /// rechecked before another confirmation. A missing session still signs in.
  Future<void> _retryReconnectRepair() {
    final repair = _repair!;
    final rejected = _rejectedBinding;
    final previous = _generation;
    final generation = _nextGeneration();
    _repair = repair;
    _rejectedBinding =
        rejected != null &&
            rejected.generation == previous &&
            rejected.subject == repair.subject &&
            rejected.pubkey == repair.pubkey
        ? (
            subject: rejected.subject,
            pubkey: rejected.pubkey,
            generation: generation,
            reason: rejected.reason,
          )
        : null;
    _set(HostedFlowStage.working);
    return _enqueue(() async {
      if (!_isCurrent(generation)()) return;
      final restored = await account.restore();
      if (!_isCurrent(generation)()) return;
      if (restored == null) {
        _repair = null;
        _rejectedBinding = null;
        _set(HostedFlowStage.signIn);
        await browser.start({'type': 'reconnect'});
        return;
      }
      if (restored.subject != repair.subject) {
        _repair = null;
        _rejectedBinding = null;
        throw AccountFailure.differentAccount;
      }
      final saved = await store.forSubject(repair.subject).read();
      if (!_isCurrent(generation)()) return;
      if (saved?.pubkey != repair.pubkey) throw AccountIdentityFailure.mismatch;
      if (account.account?.subject != repair.subject) {
        throw AccountFailure.differentAccount;
      }
      await _continue(generation);
    });
  }

  /// Re-check after a wait; a second tap is required to confirm when eligible.
  Future<void> repairIdentity() {
    final repair = _repair;
    if (!canRepairIdentity || repair == null) return Future.value();
    _automaticOfferRelay = null;
    retryRepairOffers();
    final waiting = problem == HostedFlowProblem.repairWaiting;
    final generation = _generation;
    _set(HostedFlowStage.working);
    return _enqueue(() async {
      if (waiting) throw _recheckRepair(repair, generation);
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

part of '../channel_detail_page.dart';

typedef _SoloHuddleAgent = ({String pubkey, String name});

final _soloHuddleCandidateProvider = Provider.autoDispose
    .family<AsyncValue<_SoloHuddleAgent?>, String>((ref, channelId) {
      final connected = ref.watch(
        relaySessionProvider.select(
          (state) => state.status == SessionStatus.connected,
        ),
      );
      if (!connected) {
        return AsyncError(
          StateError('Relay is disconnected.'),
          StackTrace.current,
        );
      }
      return ref
          .watch(meChatAssistantSelectionProvider(channelId))
          .when(
            skipLoadingOnRefresh: false,
            data: (agent) => agent == null
                ? const AsyncData(null)
                : ref
                      .watch(ownedCodexVoiceAgentsProvider)
                      .whenData(
                        (eligible) => eligible.contains(agent)
                            ? (
                                pubkey: agent,
                                name: ref
                                    .watch(meAssistantNamesProvider)
                                    .labelFor(agent),
                              )
                            : null,
                      ),
            error: AsyncError.new,
            loading: AsyncLoading.new,
          );
    });

Future<AsyncValue<_SoloHuddleAgent?>> _soloHuddleCandidate(
  WidgetRef ref,
  Channel channel,
) async {
  if (!channel.isMember || channel.isArchived) return const AsyncData(null);
  final result = Completer<AsyncValue<_SoloHuddleAgent?>>();
  final subscription = ref.listenManual(
    _soloHuddleCandidateProvider(channel.id),
    (_, next) {
      if (!next.isLoading && !result.isCompleted) result.complete(next);
    },
    fireImmediately: true,
  );
  try {
    // A slow inventory or first history load must not block a human call.
    return await result.future.timeout(const Duration(seconds: 8));
  } on TimeoutException catch (error, stackTrace) {
    return AsyncError(error, stackTrace);
  } finally {
    subscription.close();
  }
}

Future<({String? agentPubkey})?> _confirmNewHuddle(
  BuildContext context,
  WidgetRef ref,
  Channel channel, {
  String? dmAgent,
}) async {
  final config = ref.read(relayConfigProvider);
  final solo = channel.isSolo;
  final lookup = solo ? await _soloHuddleCandidate(ref, channel) : null;
  final agent = lookup?.asData?.value;
  if (!context.mounted || ref.read(relayConfigProvider) != config) return null;
  final confirmed = await showConfirmation(
    context: context,
    title: 'Start a Huddle?',
    message: switch ((solo, agent, lookup?.hasError, dmAgent)) {
      (true, final agent?, _, _) =>
        'Your microphone will turn on and ${agent.name} will be invited. Keep Buzz open on the desktop running this agent.',
      (true, null, true, _) =>
        'Your microphone will turn on. We couldn’t check your selected agent. No agent will join.',
      (true, null, _, _) =>
        'Your microphone will turn on. No agent will join. Select a Codex agent in this Solo chat to invite it to a new Huddle.',
      (false, _, _, String()) =>
        'Your microphone will turn on and your Codex agent will be invited. Keep Buzz open on the desktop running this agent.',
      _ =>
        'Your microphone will turn on, and others in this conversation can join.',
    },
    confirmLabel: 'Start Huddle',
  );
  return confirmed && context.mounted && ref.read(relayConfigProvider) == config
      ? (agentPubkey: solo ? agent?.pubkey : dmAgent)
      : null;
}

/// An unknown room roster is enough to join as a person, but not to add an agent.
Future<bool> _soloRoomCanInvite(
  BuildContext context,
  WidgetRef ref,
  String room,
) async {
  final config = ref.read(relayConfigProvider);
  try {
    final members = await ref.refresh(channelMembersProvider(room).future);
    if (!context.mounted ||
        ref.read(relayConfigProvider) != config ||
        members.isEmpty ||
        members.any((member) => member.isBot)) {
      return false;
    }
    final viewer = ref.read(currentPubkeyProvider);
    final agents = await fetchTrustedManagedAgentPubkeys(
      ref.read(relaySessionProvider.notifier),
      members: [
        for (final member in members)
          MemberEntry(pubkey: member.pubkey, role: member.role),
      ],
      viewerPubkey: viewer,
    );
    return context.mounted &&
        ref.read(relayConfigProvider) == config &&
        agents.isEmpty;
  } catch (_) {
    return false;
  }
}

Future<bool> _offerSoloHuddleInvite(
  BuildContext context,
  WidgetRef ref,
  Channel channel,
  String room,
) async {
  final config = ref.read(relayConfigProvider);
  final agent = (await _soloHuddleCandidate(ref, channel)).asData?.value;
  if (!context.mounted || ref.read(relayConfigProvider) != config) return false;
  if (agent == null || !await _soloRoomCanInvite(context, ref, room)) {
    return true;
  }
  if (!context.mounted || ref.read(relayConfigProvider) != config) return false;
  final confirmed = await showConfirmation(
    context: context,
    title: 'Invite ${agent.name}?',
    message:
        'This agent will be able to hear you in the Huddle. Keep Buzz open on the desktop running it.',
    confirmLabel: 'Invite and join',
  );
  if (!confirmed ||
      !context.mounted ||
      ref.read(relayConfigProvider) != config) {
    return false;
  }
  final eligible = await ref
      .read(mobileHuddleControllerProvider.notifier)
      .resolveSoloVoiceAgent(channel.id, agent.pubkey);
  if (!context.mounted || ref.read(relayConfigProvider) != config) return false;
  if (eligible == null) {
    throw StateError('This agent is no longer available for voice.');
  }
  // Another participant may have invited an agent while the dialog was open.
  if (await _soloRoomCanInvite(context, ref, room) &&
      context.mounted &&
      ref.read(relayConfigProvider) == config) {
    await ref
        .read(channelActionsProvider)
        .addMembers(channelId: room, pubkeys: [eligible], role: 'bot');
  }
  return true;
}

Future<void> _openMobileHuddle({
  required BuildContext context,
  required WidgetRef ref,
  required _HuddleInvite invite,
}) async {
  final config = ref.read(relayConfigProvider);
  final nsec = config.nsec;
  if (nsec == null || nsec.isEmpty) {
    ScaffoldMessenger.of(context).showFeedbackSnackBar(
      const SnackBar(content: Text('A paired identity is required.')),
      kind: ToastKind.generic,
    );
    return;
  }

  final active = ref.read(huddleSessionProvider);
  if (active.ephemeralChannelId == invite.ephemeralChannelId &&
      active.isInSession) {
    _showMobileHuddleCall(context: context, ref: ref, invite: invite);
    return;
  }
  // A start that is still finishing, or rolling back, owns its Huddle.
  if (ref
      .read(mobileHuddleControllerProvider.notifier)
      .ownsPendingStart(invite.ephemeralChannelId)) {
    _showHuddleNotReady(context);
    return;
  }

  try {
    final channel = ref.read(channelByIdProvider(invite.parentChannelId));
    if (channel?.isSolo == true) {
      if (!await _offerSoloHuddleInvite(
        context,
        ref,
        channel!,
        invite.ephemeralChannelId,
      )) {
        return;
      }
    } else if (ref.read(dmVoiceCandidateProvider(invite.parentChannelId)) !=
        null) {
      ref.invalidate(ownedAgentDirectoryProvider);
      ref.invalidate(identityArchivesProvider);
      final agents = await ref.read(ownedCodexVoiceAgentsProvider.future);
      if (!context.mounted) return;
      final agent = dmVoiceAgent(
        channel!,
        ref.read(currentPubkeyProvider),
        agents,
      );
      if (agent == null) {
        throw StateError('This agent is no longer available for voice.');
      }
      {
        final members = await ref.refresh(
          channelMembersProvider(invite.ephemeralChannelId).future,
        );
        if (!context.mounted) return;
        if (!members.any((member) => member.pubkey == agent)) {
          final confirmed = await showConfirmation(
            context: context,
            title: 'Invite your agent?',
            message:
                'Your Codex agent is not invited to this Huddle. Invite it to hear this call? Keep Buzz open on the desktop running this agent.',
            confirmLabel: 'Invite and join',
          );
          if (!confirmed || !context.mounted) return;
          ref.invalidate(ownedAgentDirectoryProvider);
          ref.invalidate(identityArchivesProvider);
          final currentAgents = await ref.read(
            ownedCodexVoiceAgentsProvider.future,
          );
          if (!context.mounted) return;
          if (!currentAgents.contains(agent)) {
            throw StateError('This agent is no longer available for voice.');
          }
          await ref
              .read(channelActionsProvider)
              .addMembers(
                channelId: invite.ephemeralChannelId,
                pubkeys: [agent],
                role: 'bot',
              );
          if (!context.mounted) return;
        }
      }
    }
  } catch (error) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showFeedbackSnackBar(
      SnackBar(content: Text(_huddleActionError(error))),
      kind: ToastKind.error,
    );
    return;
  }

  if (!context.mounted || ref.read(relayConfigProvider) != config) return;
  final session = ref.read(huddleSessionProvider);
  _showMobileHuddleCall(context: context, ref: ref, invite: invite);
  if (session.ephemeralChannelId != invite.ephemeralChannelId ||
      session.phase == HuddleSessionPhase.idle ||
      session.phase == HuddleSessionPhase.failed) {
    unawaited(
      ref
          .read(mobileHuddleControllerProvider.notifier)
          .join(
            parentChannelId: invite.parentChannelId,
            ephemeralChannelId: invite.ephemeralChannelId,
            startedBy: invite.startedBy,
            startedEventId: invite.startedEventId,
          ),
    );
  }
}

final _agentConnectionTimeoutProvider = FutureProvider.autoDispose
    .family<bool, String>((ref, room) {
      final elapsed = Completer<bool>();
      final timer = Timer(
        const Duration(seconds: 15),
        () => elapsed.complete(true),
      );
      ref.onDispose(timer.cancel);
      return elapsed.future;
    });

class _HuddleAgentConnectionNotice extends ConsumerWidget {
  const _HuddleAgentConnectionNotice({required this.invite});
  final _HuddleInvite invite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channel = ref.watch(channelByIdProvider(invite.parentChannelId));
    final session = ref.watch(huddleSessionProvider);
    if (channel == null ||
        !session.isConnected ||
        !(channel.isSolo ||
            (channel.isDm && channel.participantPubkeys.toSet().length == 2))) {
      return const SizedBox.shrink();
    }
    final members =
        ref.watch(channelMembersProvider(invite.ephemeralChannelId)).value ??
        const <ChannelMember>[];
    final eligible =
        ref.watch(ownedCodexVoiceAgentsProvider).value ?? const <String>{};
    final expected = channel.isSolo
        ? members
              .map((member) => member.pubkey)
              .where(eligible.contains)
              .toSet()
        : {
            for (final member in members)
              if (member.isBot) member.pubkey,
            ...channel.participantPubkeys.where(eligible.contains),
          };
    if (expected.isEmpty ||
        (channel.isSolo
            ? expected.any(session.participantPubkeys.contains)
            : expected.every(session.participantPubkeys.contains))) {
      return const SizedBox.shrink();
    }
    final expired =
        ref
            .watch(_agentConnectionTimeoutProvider(invite.ephemeralChannelId))
            .value ==
        true;
    return Semantics(
      liveRegion: true,
      child: Column(
        children: [
          Text(
            expired
                ? 'Your agent has not connected. Open Buzz on its desktop and check that the agent is running, then start a new Huddle.'
                : 'Connecting to your agent…',
            textAlign: TextAlign.center,
          ),
          if (expired)
            TextButton(
              onPressed: () async {
                await _startReplacementHuddle(
                  context: context,
                  ref: ref,
                  parentChannelId: invite.parentChannelId,
                  leaveCurrent: true,
                );
              },
              child: const Text('Start a new Huddle'),
            ),
        ],
      ),
    );
  }
}

void _showHuddleNotReady(BuildContext context) {
  ScaffoldMessenger.of(context).showFeedbackSnackBar(
    const SnackBar(content: Text("This Huddle isn't ready to join.")),
    kind: ToastKind.generic,
  );
}

part of '../compose_bar.dart';

/// The rows the open mention chooser shows, and the shown rows that can no
/// longer be chosen. A row keeps its place while the query and the opening
/// stay the same (portable mention rules, section 6).
///
/// The chooser sits on the composer and grows upward, so a taller chooser
/// moves every shown row. While the directory search can still add people
/// for this query, `reserveHeight` holds the chooser at full height so a
/// late row fills empty space instead of moving the row under a finger.
/// The reservation lasts until the query or the opening changes.
/// `searching` is true only while that search is still running. `quiet` is
/// set for an `@.name` query, whose pick won't notify the person; its rows
/// leave out whoever the send notifies anyway.
typedef _MentionRows = ({
  List<MentionCandidate> rows,
  Set<String> unavailable,
  bool searchFailed,
  bool reserveHeight,
  bool searching,
  bool quiet,
});

_MentionRows _useMentionRows(
  WidgetRef ref, {
  required String channelId,
  required String? query,
  required int opening,
  required Set<String>? quietExcluded,
}) {
  final args = query == null
      ? null
      : (
          channelId: channelId,
          query: query,
          opening: opening,
          quiet: quietExcluded != null,
        );
  final ranked = args == null
      ? const <MentionCandidate>[]
      : ref.watch(mentionCandidatesProvider(args));
  final searchFailed =
      args != null && ref.watch(mentionSearchFailedProvider(args));
  final pending = args != null && ref.watch(mentionSearchPendingProvider(args));
  final shown = useStableMentionRows(
    ranked,
    query: query ?? '',
    opening: opening,
    pending: pending,
  );
  if (query == null) return _noMentionRows;
  return (
    rows: quietExcluded == null
        ? shown.rows
        : [
            for (final row in shown.rows)
              if (!quietExcluded.contains(row.pubkey.toLowerCase())) row,
          ],
    unavailable: shown.unavailable,
    searchFailed: searchFailed,
    reserveHeight: shown.reserveHeight,
    searching: pending,
    quiet: quietExcluded != null,
  );
}

/// Section 5: the shown row that Space selects after [query], or null. The
/// exact-name check uses every ranked choice, not only the capped rows.
MentionCandidate? _spaceMention(
  WidgetRef ref, {
  required String channelId,
  required String query,
  required int opening,
  required _MentionRows shown,
  required String? viewer,
  required Set<String>? quietExcluded,
}) {
  final ranked = ref.read(
    mentionCandidatesProvider((
      channelId: channelId,
      query: query,
      opening: opening,
      quiet: quietExcluded != null,
    )),
  );
  // A quiet name settles only on whom the chooser offers.
  final key = exactMention([
    for (final candidate in ranked)
      if (quietExcluded?.contains(candidate.pubkey.toLowerCase()) != true)
        mentionChoiceOf(candidate, viewer),
  ], query);
  if (key == null || shown.unavailable.contains(key)) return null;
  return shown.rows.where((row) => row.pubkey == key).firstOrNull;
}

const _noMentionRows = (
  rows: <MentionCandidate>[],
  unavailable: <String>{},
  searchFailed: false,
  reserveHeight: false,
  searching: false,
  quiet: false,
);

/// A one-to-one DM's other member, who gets every message there, or null.
String? _oneToOnePartner(
  Channel? channel,
  List<ChannelMember>? Function() members,
  String? viewer,
) {
  // Only a known DM reads its members: a New Solo draft's local key or a
  // stream must not ask the relay for a roster.
  if (channel == null || !channel.isDm) return null;
  final others = {
    for (final key in dmParticipantPubkeys(channel, members()))
      key.toLowerCase(),
  }..remove(viewer?.toLowerCase());
  return others.length == 1 ? others.single : null;
}

/// One editor's `@` chooser: the open query, its shown rows, and the chip a
/// pick or a typed terminator inserts. The composer and the message edit
/// sheet share it, so both follow the same trigger, ranking, search,
/// selection and binding rules. An `@.name` query searches the name after
/// the dot; in the composer its pick is a quiet chip, which names the person
/// without notifying them (buzz-app `quiet-mentions.ts`).
class _MentionChooser {
  /// The open query after its `@`, or null while no chooser is open, as
  /// of this build.
  final String? query;

  /// The query as it is now, ahead of the next frame: a hardware key can
  /// arrive after an edit changed the query but before its rows rendered.
  final ValueListenable<String?> liveQuery;
  final _MentionRows rows;

  /// Replaces the open query with a chip bound to [candidate], followed by
  /// [separator]: a space, or the closing punctuation that selected it.
  final void Function(MentionCandidate candidate, {String separator}) insert;

  /// Closes the chooser; the text is untouched.
  final VoidCallback close;

  /// Searches the directory again for the open query.
  final VoidCallback retrySearch;

  /// Why a send can't name [quiet] people without notifying them, or null:
  /// the conversation notifies them anyway, or there are too many.
  /// [addressed] says whether the send notifies anyone, which takes it from
  /// the Solo agent where tags address the send.
  final String? Function(List<QuietMention> quiet, {required bool addressed})
  quietRefusal;

  /// Follows one editor change. Returns true while a query is open after
  /// it, or when the typed character selected a name and the text changed;
  /// false when the caret is not at a query.
  final bool Function(TextEditingValue previous, TextEditingValue current)
  track;

  const _MentionChooser({
    required this.query,
    required this.liveQuery,
    required this.rows,
    required this.insert,
    required this.close,
    required this.retrySearch,
    required this.quietRefusal,
    required this.track,
  });
}

_MentionChooser _useMentionChooser(
  WidgetRef ref, {
  required String channelId,
  required _MarkdownEditingController controller,
  required FocusNode focusNode,
  required ObjectRef<bool> isModifyingText,
  required String? viewer,
  bool quietPicks = true,
  String? soloAgent,
  // Whether a tag sends the message instead of to [soloAgent]. A new Solo
  // chat's first message goes to its agent whatever it tags.
  bool tagsAddress = true,
}) {
  final context = useContext();
  final query = useState<String?>(null);
  final startIdx = useState(-1);
  // Counts chooser openings: a new `@` starts fresh rows and searches.
  final opening = useRef(0);
  final shown = useRef<_MentionRows>(_noMentionRows);
  final viewerRef = useRef(viewer)..value = viewer;
  // The editor listener outlives a rebuild, so it reads the agent the
  // Solo chat sends to now, not the one it had when it was installed.
  final soloAgentRef = useRef(soloAgent)..value = soloAgent;
  String? soloAgentKey() => soloAgentRef.value?.toLowerCase();
  String? partner() => _oneToOnePartner(
    ref.read(channelByIdProvider(channelId)),
    () => ref.read(channelMembersProvider(channelId)).asData?.value,
    viewerRef.value,
  );
  // Whom an `@.` query leaves out: the viewer, and whoever the send
  // notifies anyway. Where [tagsAddress], a notifying chip addresses the
  // send instead of the Solo agent, so the agent can then be named. Null
  // for an ordinary query.
  Set<String>? quietExcluded(String? raw) =>
      quietPicks && raw != null && quietMentionQuery(raw) != null
      ? {
          ?viewerRef.value?.toLowerCase(),
          ?partner(),
          if (!tagsAddress || !controller.mentions.any((m) => !m.quiet))
            ?soloAgentKey(),
        }
      : null;
  String? search(String? raw) =>
      raw == null ? null : quietMentionQuery(raw) ?? raw;

  bool insert(MentionCandidate candidate, {String separator = ' '}) {
    final quiet = quietExcluded(query.value) != null;
    // As on desktop, a quiet pick past the limit is refused whole.
    if (quiet &&
        {
              for (final m in controller.mentions)
                if (m.quiet) m.pubkey.toLowerCase(),
              candidate.pubkey.toLowerCase(),
            }.length >
            maxQuietMentions) {
      ScaffoldMessenger.maybeOf(context)?.showFeedbackSnackBar(
        const SnackBar(content: Text(quietMentionLimit)),
        kind: ToastKind.error,
      );
      return false;
    }
    // A quiet name is not a recipient, so it joins no mention history.
    if (!quiet) {
      ref
          .read(mentionHistoryProvider.notifier)
          .remember(channelId, candidate.pubkey);
    }
    final text = controller.text;
    final start = startIdx.value.clamp(0, text.length);
    final cursor =
        (controller.selection.isValid
                ? controller.selection.baseOffset
                : text.length)
            .clamp(start, text.length);
    isModifyingText.value = true;
    try {
      controller.insertMention(
        start: start,
        end: cursor,
        candidate: candidate,
        separator: separator,
        quiet: quiet,
      );
    } finally {
      isModifyingText.value = false;
    }
    focusNode.requestFocus();
    query.value = null;
    return true;
  }

  bool track(TextEditingValue previous, TextEditingValue current) {
    final text = current.text;
    final sel = current.selection;
    if (!sel.isValid || !sel.isCollapsed || sel.baseOffset < 1) {
      query.value = null;
      return false;
    }
    var open = findMentionQuery(text, sel.baseOffset);
    if (open != null &&
        _startsSelectedMention(controller.bindings, open.start)) {
      open = null;
    }

    // Space or closing punctuation typed straight after an exact, unique
    // name selects it (section 5); the typed character stays after the
    // chip. Otherwise the character joins the query.
    final previousQuery = query.value;
    if (open != null &&
        previousQuery != null &&
        previousQuery.trim().isNotEmpty &&
        open.start == startIdx.value &&
        open.query.length == previousQuery.length + 1 &&
        open.query.startsWith(previousQuery) &&
        text.length == previous.text.length + 1) {
      final typed = open.query.substring(previousQuery.length);
      final chosen = mentionTerminator(typed)
          ? _spaceMention(
              ref,
              channelId: channelId,
              query: search(previousQuery)!,
              opening: opening.value,
              shown: shown.value,
              viewer: viewerRef.value,
              quietExcluded: quietExcluded(previousQuery),
            )
          : null;
      if (chosen != null && insert(chosen, separator: typed)) return true;
    }

    if (open == null) {
      query.value = null;
      return false;
    }
    if (previousQuery == null || startIdx.value != open.start) {
      opening.value++;
    }
    query.value = open.query;
    startIdx.value = open.start;
    return true;
  }

  // Ranked rows; shown rows hold still while the query stays.
  final rows = _useMentionRows(
    ref,
    channelId: channelId,
    query: search(query.value),
    opening: opening.value,
    quietExcluded: quietExcluded(query.value),
  );
  shown.value = rows;

  // Resolve owner names for the visible "managed by …" subtitles.
  useEffect(() {
    final ownerPubkeys = [for (final s in rows.rows) ?s.ownerPubkey];
    if (ownerPubkeys.isNotEmpty) {
      ref.read(userCacheProvider.notifier).preload(ownerPubkeys);
    }
    return null;
  }, [rows.rows.length, query.value]);

  return _MentionChooser(
    query: query.value,
    liveQuery: query,
    rows: rows,
    insert: insert,
    close: () => query.value = null,
    retrySearch: () {
      if (search(query.value) case final open?) {
        ref.invalidate(mentionUserSearchProvider(open));
      }
    },
    quietRefusal: (quiet, {required addressed}) => quietMentionRefusal(
      quiet,
      partner: partner(),
      soloAgent: addressed && tagsAddress ? null : soloAgentKey(),
    ),
    track: track,
  );
}

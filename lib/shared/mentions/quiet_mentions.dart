/// Rules for naming people without notifying them (`@.Name`), as buzz-app's
/// `src/features/messages/quiet-mentions.ts` and the quiet mentions section
/// of `src/bundled/mentions/README.md` state them. A quiet name is sent as a
/// two-field `mention` tag with no `p` tag.
library;

/// The most people one message can name without notifying them.
const maxQuietMentions = 32;

/// Why a draft can't name another person without notifying them.
const quietMentionLimit =
    'You can name up to $maxQuietMentions people without notifying them.';

/// The query of an `@.name` search: the name after the dot, or null when
/// [query], the text after `@`, doesn't start with one.
String? quietMentionQuery(String query) =>
    query.startsWith('.') ? query.substring(1) : null;

/// One person a draft names without notifying them.
typedef QuietMention = ({String pubkey, String name});

String _names(Iterable<QuietMention> people) {
  final unique = {for (final person in people) person.name}.toList();
  return unique.length > 1
      ? '${unique.sublist(0, unique.length - 1).join(', ')} and ${unique.last}'
      : unique.firstOrNull ?? '';
}

/// Why a send can't name [quiet] people without notifying them, or null.
/// [partner] is a one-to-one DM's other member, who gets every message
/// there; [soloAgent] is the agent a Solo chat sends the message to, whom no
/// tag can quiet. Keys are lowercase.
String? quietMentionRefusal(
  List<QuietMention> quiet, {
  String? partner,
  String? soloAgent,
}) {
  if (quiet.isEmpty) return null;
  final addressed = quiet.where((person) => person.pubkey == partner);
  if (addressed.isNotEmpty) {
    return "${_names(addressed)} already gets every message in this DM, so you can't name them without notifying them.";
  }
  final picked = quiet.where((person) => person.pubkey == soloAgent);
  if (picked.isNotEmpty) {
    return "${_names(picked)} is already the agent you're sending to, so you can't name them without notifying them. Choose another agent in the chat header first.";
  }
  if ({for (final person in quiet) person.pubkey}.length > maxQuietMentions) {
    return quietMentionLimit;
  }
  return null;
}

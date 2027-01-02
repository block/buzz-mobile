import 'package:buzz/shared/relay/relay.dart';

/// The kinds NIP-LM's mentions filter reads by `p`.
const mentionsKindsByP = {9, 40003, 40007, 46010};

/// The kinds it also reads by `g`, with the groups marker.
const mentionsKindsByG = {9, 40002, 40003, 45001, 45003};

const _marker = 'buzz:mentions';
const _groupsMarker = 'buzz:mentions-groups';
const _maxP = 256;

/// The relay's answer to the marker pair while its group mentions are off.
const groupMentionsOff = 'unsupported: group mentions are not enabled';

List<Object?>? _values(Map<String, dynamic> filter, String key) =>
    filter[key] as List?;

bool _has(Map<String, dynamic> filter, String marker) =>
    _values(filter, '#t')?.contains(marker) ?? false;

/// A `#t` that isn't a list of strings, which the relay refuses in any filter.
/// It counts as a mentions request here so that it is refused and recorded.
bool _malformedT(Map<String, dynamic> filter) =>
    filter.containsKey('#t') && !_strings(filter['#t']);

bool _strings(Object? value) =>
    value is List && value.every((v) => v is String);

/// Whether the relay takes a REQ of [filters] as a mentions-of-me request.
bool isMentionsReq(
  List<Map<String, dynamic>> filters, {
  bool groupsOn = true,
}) => filters.any(
  (f) =>
      _malformedT(f) ||
      _has(f, _marker) ||
      (groupsOn && _has(f, _groupsMarker)),
);

/// Whether it takes a `POST /query` of [filters] as one. Only the groups
/// marker asks for it there: `buzz:mentions` alone is an ordinary `#t` value,
/// which no event carries.
bool isMentionsQuery(
  List<Map<String, dynamic>> filters, {
  bool groupsOn = true,
}) => filters.any(
  (f) =>
      _malformedT(f) ||
      _has(f, _groupsMarker) && (groupsOn || _has(f, _marker)),
);

/// Whether [event] mentions [reader] as a mentions [filter] the relay took
/// asks: by `p`, or with the groups marker by a `g` that [inGroup] accepts,
/// each only for its own kinds, and never by the reader's own `g`. Any other
/// tag of the filter, and any `#t` beside the markers, narrows both
/// (`reader_groups::p_side` and `GroupSide`). The caller checks what isn't a
/// tag, such as the times.
bool mentionsMatch(
  Map<String, dynamic> filter,
  NostrEvent event, {
  required String reader,
  required bool Function(String group) inGroup,
}) {
  bool tagged(String name, bool Function(String value) accepts) =>
      event.tags.any((t) => t.length > 1 && t[0] == name && accepts(t[1]));
  for (final MapEntry(:key, :value) in filter.entries) {
    if (!key.startsWith('#') || key == '#p') continue;
    final wanted = {...value as List};
    if (key == '#t') {
      wanted.removeAll([_marker, _groupsMarker]);
      if (wanted.isEmpty) continue;
    }
    if (!tagged(key.substring(1), wanted.contains)) return false;
  }
  return (mentionsKindsByP.contains(event.kind) &&
          tagged('p', _values(filter, '#p')!.contains)) ||
      (_has(filter, _groupsMarker) &&
          mentionsKindsByG.contains(event.kind) &&
          event.pubkey != reader &&
          tagged('g', inGroup));
}

final _hexId = RegExp(r'^[0-9a-fA-F]{64}$');

/// What the relay's filter type can't hold, which it refuses before any rule
/// of the mentions filter; null when it can.
String? _unparsable(Map<String, dynamic> filter) {
  bool whole(Object? value) => value is int && value >= 0;
  bool ids(Object? value) =>
      _strings(value) &&
      (value! as List).every((v) => _hexId.hasMatch(v as String));
  for (final MapEntry(:key, :value) in filter.entries) {
    final ok = switch (key) {
      'kinds' =>
        value == null ||
            (value is List &&
                value.every((k) => whole(k) && (k as int) <= 65535)),
      'since' || 'until' || 'limit' => value == null || whole(value),
      'ids' || 'authors' => value == null || ids(value),
      'search' => value == null || value is String,
      _ => !RegExp(r'^#[a-zA-Z]$').hasMatch(key) || _strings(value),
    };
    if (!ok) return 'invalid filters: $key';
  }
  return null;
}

/// Why the relay refuses the mentions read [filters] of [reader] as a
/// `POST /query`, or null when it takes it: [mentionsRefusal], and what only
/// history has, a cursor and `consistency` (`reader_mentions::query`).
String? mentionsQueryRefusal(
  List<Map<String, dynamic>> filters, {
  required String reader,
  bool groupsOn = true,
}) {
  final refusal = mentionsRefusal(filters, reader: reader, groupsOn: groupsOn);
  if (refusal != null) return refusal;
  final filter = filters.single;
  if (filter.containsKey('before_id')) {
    final id = filter['before_id'];
    if (id is! String || !_hexId.hasMatch(id)) {
      return 'before_id must be a 64-char hex event id';
    }
    if (filter['until'] == null) return 'before_id requires until to be set';
  }
  if (filter.containsKey('consistency') && filter['consistency'] != 'strong') {
    return 'consistency must be "strong" when present';
  }
  return null;
}

/// Why the relay refuses the mentions request [filters] of [reader], or null
/// when it takes it: the rules and wording of block/buzz's
/// `addressed::parse_req`, in its order. A REQ gets the reason as its CLOSED,
/// a `POST /query` ([mentionsQueryRefusal]) as a 400's `error`.
String? mentionsRefusal(
  List<Map<String, dynamic>> filters, {
  required String reader,
  bool groupsOn = true,
}) {
  final unparsable = filters.map(_unparsable).nonNulls.firstOrNull;
  if (unparsable != null) return unparsable;
  if (!groupsOn &&
      filters.any((f) => _has(f, _marker) && _has(f, _groupsMarker))) {
    return groupMentionsOff;
  }
  if (filters.length != 1) {
    return 'invalid: a $_marker filter must be the only filter in its REQ';
  }
  final filter = filters.single;
  final byGroups = groupsOn && _has(filter, _groupsMarker);
  final people = _values(filter, '#p')?.toSet() ?? const {};
  if (byGroups) {
    if (!_has(filter, _marker)) {
      return 'invalid: $_groupsMarker is only valid beside $_marker';
    }
    if (filter.containsKey('#g')) {
      return 'invalid: $_groupsMarker cannot name groups (#g)';
    }
    if (people.length != 1 || people.single != reader) {
      return 'invalid: $_groupsMarker requires #p to be exactly your own '
          'pubkey';
    }
  }
  final allowed = {...mentionsKindsByP, if (byGroups) ...mentionsKindsByG};
  final kinds = _values(filter, 'kinds') ?? const [];
  if (kinds.isEmpty || !allowed.containsAll(kinds)) {
    return 'invalid: ${byGroups ? _groupsMarker : _marker} requires kinds '
        'within $allowed';
  }
  if (filter.containsKey('#h')) {
    return 'invalid: $_marker cannot name a channel (#h)';
  }
  if (filter['ids'] != null || filter['search'] != null) {
    return 'invalid: $_marker does not take ids or search';
  }
  if (people.isEmpty) return 'invalid: $_marker requires #p';
  if (people.length > _maxP) {
    return 'restricted: $_marker allows at most $_maxP #p values';
  }
  return null;
}

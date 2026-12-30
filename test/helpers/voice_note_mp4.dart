import 'dart:convert';

/// Older desktop recordings have a longer blank video track.
List<int> voiceNoteHeader(int seconds) {
  List<int> box(String type, List<int> body) => [
    0,
    0,
    0,
    body.length + 8,
    ...ascii.encode(type),
    ...body,
  ];
  List<int> timing(int length) => [
    ...List.filled(12, 0),
    0,
    0,
    0,
    1,
    0,
    0,
    0,
    length,
  ];
  List<int> track(String kind, int length) => box(
    'trak',
    box('mdia', [
      ...box('mdhd', timing(length)),
      ...box('hdlr', [...List.filled(8, 0), ...ascii.encode(kind)]),
    ]),
  );
  return box('moov', [
    ...box('mvhd', timing(61)),
    ...track('vide', 61),
    ...track('soun', seconds),
  ]);
}

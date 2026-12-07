import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:buzz/features/forum/forum_models.dart';
import 'package:buzz/features/forum/forum_reader.dart';
import 'package:buzz/shared/relay/channel_window.dart';

class _Response implements ForumReadResponse {
  final String scope;
  const _Response(this.scope);
  @override
  bool get hasMore => false;
  @override
  bool get isLoadingMore => false;
  @override
  Object? get loadMoreError => null;
  @override
  Object? get refreshError => null;
}

class _Source implements ForumSource<_Response> {
  final String scope;
  final bool fails;
  const _Source(this.scope, {this.fails = false});

  @override
  Future<ChannelWindowPage> fetch(ChannelPageCursor? cursor) async {
    if (fails) throw StateError('first read failed');
    return const ChannelWindowPage(
      startCursor: null,
      rows: [],
      aux: [],
      nextCursor: null,
      hasMore: false,
    );
  }

  @override
  _Response render(
    ChannelWindowStore store, {
    bool loadingMore = false,
    Object? loadMoreError,
    Object? refreshError,
  }) => _Response(scope);
}

final _scope = NotifierProvider<_Scope, String>(_Scope.new);

class _Scope extends Notifier<String> {
  @override
  String build() => 'first';
  void set(String value) => state = value;
}

class _Reader extends ForumReader<_Response> {
  @override
  Future<ForumSource<_Response>> open(void Function() checkActive) async {
    final scope = ref.watch(_scope);
    return _Source(scope, fails: scope != 'first');
  }

  /// Stands in for a change in the evidence a render depends on.
  void evidenceChanged() => renderAgain();
}

final _reader = AsyncNotifierProvider<_Reader, _Response>(_Reader.new);

void main() {
  test('evidence that changes after a failed reload keeps the error and '
      'shows nothing from the scope read before it', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final sub = c.listen(_reader, (_, _) {});
    addTearDown(sub.close);
    expect((await c.read(_reader.future)).scope, 'first');

    c.read(_scope.notifier).set('second');
    await expectLater(c.read(_reader.future), throwsStateError);
    expect(c.read(_reader).hasError, isTrue);

    c.read(_reader.notifier).evidenceChanged();

    final state = c.read(_reader);
    expect(state.hasError, isTrue);
    expect(state, isNot(isA<AsyncData<_Response>>()));
  });

  test('evidence that changes after a successful read renders again', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final sub = c.listen(_reader, (_, _) {});
    addTearDown(sub.close);
    final first = await c.read(_reader.future);

    c.read(_reader.notifier).evidenceChanged();

    final next = c.read(_reader).requireValue;
    expect(next.scope, 'first');
    expect(identical(next, first), isFalse);
  });
}

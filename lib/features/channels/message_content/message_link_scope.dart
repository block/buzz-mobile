part of '../message_content.dart';

// Only a scheme or Markdown escapes/entities can become a message destination.
// The actual link decision belongs to the parser's inlineLinkBuilder.
final _possibleMessageLink = RegExp(
  r'buzz:|\\|&#|&[A-Za-z]+;',
  caseSensitive: false,
);

Widget _wrapMarkdownMessageLinks(
  String text, {
  required Key key,
  required Widget child,
}) => _possibleMessageLink.hasMatch(text)
    ? _MarkdownMessageLinks(key: key, child: child)
    : KeyedSubtree(key: key, child: child);

/// gpt_markdown caches its parsed spans. An inherited dependency lets its
/// renderer refresh them in place when a parsed message link gets a new label.
class _MarkdownMessageLinks extends HookWidget {
  const _MarkdownMessageLinks({required super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final container = ProviderScope.containerOf(context);
    final labels = useMemoized(() => _MessageLinkLabels(container), [
      container,
    ]);
    useEffect(() => labels.dispose, [labels]);
    return _MessageLinkScope(notifier: labels, child: child);
  }
}

class _MessageLinkScope extends InheritedNotifier<_MessageLinkLabels> {
  const _MessageLinkScope({required super.notifier, required super.child});

  static String label(
    BuildContext context,
    MessageDeepLink link,
    String? knownName,
  ) {
    final labels = context
        .dependOnInheritedWidgetOfExactType<_MessageLinkScope>()
        ?.notifier;
    return labels?.read(link, knownName) ?? 'Message';
  }
}

/// Listens only to links the Markdown parser actually renders. Repeated
/// occurrences in the same message share a listener.
class _MessageLinkLabels extends ChangeNotifier {
  _MessageLinkLabels(this.container);
  final ProviderContainer container;
  final subscriptions =
      <
        ({MessageDeepLink link, String? knownName}),
        ProviderSubscription<String>
      >{};

  String read(MessageDeepLink link, String? knownName) {
    final key = (link: link, knownName: knownName);
    final subscription = subscriptions.putIfAbsent(
      key,
      () => container.listen(
        linkedMessageLabelProvider((
          link: link,
          knownName: knownName,
          cacheOnly: false,
        )),
        (_, _) => notifyListeners(),
      ),
    );
    return subscription.read();
  }

  @override
  void dispose() {
    for (final subscription in subscriptions.values) {
      subscription.close();
    }
    super.dispose();
  }
}

/// Pointer interactions follow the text across soft wraps. The adjacent icon
/// supplies one accessibility stop with the label, tap and long-press actions.
class _LinkLabelSpan extends TextSpan {
  const _LinkLabelSpan({required String super.text, required super.recognizer});

  @override
  void computeSemanticsInformation(
    List<InlineSpanSemanticsInformation> collector, {
    Locale? inheritedLocale,
    bool inheritedSpellOut = false,
  }) {
    collector.add(InlineSpanSemanticsInformation(text!, semanticsLabel: ''));
  }
}

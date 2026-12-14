part of '../message_content.dart';

/// A [maxLines] preview of a message for list rows such as the inbox and
/// search results.
///
/// The preview is one [Text.rich] built by [messagePreviewPieces], not
/// parsed Markdown: mentions, channels and custom emoji keep their chips,
/// links show their label and media shows its kind. Opening the row shows the
/// message in full.
class MessagePreview extends HookConsumerWidget {
  final String content;
  final Map<String, String> mentionNames;
  final Map<String, String> mentionLabels;
  final Set<String> agentMentionPubkeys;
  final List<List<String>> tags;
  final int maxLines;
  final TextStyle? baseStyle;
  final TextAlign? textAlign;

  /// Draws links as links that open their target, as in the thread view.
  final bool openLinks;

  /// Opens a channel link; without it, the deep-link dispatcher does.
  final void Function(String channelId)? onChannelTap;

  const MessagePreview({
    super.key,
    required this.content,
    this.mentionNames = const {},
    this.mentionLabels = const {},
    this.agentMentionPubkeys = const {},
    this.tags = const [],
    this.maxLines = 2,
    this.baseStyle,
    this.textAlign,
    this.openLinks = false,
    this.onChannelTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style =
        baseStyle ??
        context.textTheme.bodyMedium?.copyWith(color: context.colors.onSurface);
    final mentionPubkeys = loadMentionProfiles(ref, tags, mentionNames);
    final channelNames = ref.watch(channelIdsByNameProvider);
    final palette = ref.watch(customEmojiListProvider);
    final pieces = useMemoized(
      () {
        final source = messagePreviewSource(content, maxLines: maxLines);
        return messagePreviewPieces(
          normalizeBareLinks(source),
          maxLines: maxLines,
          mentionBindings: renderedMentionBindings(
            source,
            mentionNames,
            mentionPubkeys,
          ),
          mentionNames: mentionNames,
          mentionLabels: mentionLabels,
          customEmoji: _referencedCustomEmoji(
            source,
            _mergeCustomEmoji(customEmojiFromTags(tags), palette),
          ),
          channelNames: channelNames,
          imetaByUrl: {
            for (final entry in parseImetaTags(tags).entries)
              normalizeMarkdownDestination(entry.key): entry.value,
          },
          links: openLinks,
        );
      },
      [
        content,
        tags,
        maxLines,
        mentionNames,
        mentionLabels,
        channelNames,
        palette,
        openLinks,
      ],
    );
    final channelTap = useRef(onChannelTap)..value = onChannelTap;
    final recognizers = useMemoized(
      () => {
        for (final piece in pieces.whereType<PreviewLink>())
          piece: TapGestureRecognizer()
            ..onTap = () =>
                unawaited(_openLink(context, ref, piece, channelTap.value)),
      },
      [pieces],
    );
    useEffect(
      () => () {
        for (final recognizer in recognizers.values) {
          recognizer.dispose();
        }
      },
      [recognizers],
    );
    if (pieces.isEmpty) return const SizedBox.shrink();

    final agents = {for (final key in agentMentionPubkeys) key.toLowerCase()};
    final mutedStyle = style?.copyWith(color: context.colors.onSurfaceVariant);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          for (final piece in pieces)
            switch (piece) {
              PreviewText(:final text, :final emphasis) => TextSpan(
                text: text,
                style: _emphasisStyle(emphasis),
              ),
              PreviewLink(:final label, :final message, :final emphasis) =>
                TextSpan(
                  text: message == null
                      ? label
                      : ref.watch(
                          linkedMessageLabelProvider((
                            link: message,
                            knownName: _channelNameForId(
                              channelNames,
                              message.channelId,
                            ),
                            cacheOnly: true,
                          )),
                        ),
                  style:
                      TextStyle(
                            color: context.colors.tertiary,
                            decoration: TextDecoration.underline,
                          )
                          .merge(_emphasisStyle(emphasis))
                          .copyWith(
                            decoration:
                                emphasis == PreviewEmphasis.strikethrough
                                ? TextDecoration.combine([
                                    TextDecoration.underline,
                                    TextDecoration.lineThrough,
                                  ])
                                : TextDecoration.underline,
                          ),
                  recognizer: recognizers[piece],
                ),
              PreviewMessageLink(:final link) => TextSpan(
                text: ref.watch(
                  linkedMessageLabelProvider((
                    link: link,
                    knownName: _channelNameForId(channelNames, link.channelId),
                    cacheOnly: true,
                  )),
                ),
              ),
              PreviewMention(
                :final pubkey,
                :final label,
                :final semanticsLabel,
              ) =>
                WidgetSpan(
                  alignment: PlaceholderAlignment.baseline,
                  baseline: TextBaseline.alphabetic,
                  child: MessageMentionPill(
                    label: label,
                    pubkey: pubkey,
                    semanticsLabel: semanticsLabel,
                    isAgent: agents.contains(pubkey),
                    textStyle: style,
                    showPortrait: false,
                  ),
                ),
              PreviewEmoji(:final shortcode, :final url) => WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: CustomEmojiImage(
                  shortcode: shortcode,
                  url: url,
                  size: kCustomEmojiInlineSize,
                ),
              ),
              PreviewChannel(:final name) => WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: _TokenPill(
                  icon: BuzzIcons.hash,
                  semanticLabel: 'Channel $name',
                  text: name,
                  textStyle: style?.copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              PreviewMedia(:final kind) => TextSpan(
                text: switch (kind) {
                  MessageMediaKind.image => 'Image',
                  MessageMediaKind.video => 'Video',
                  MessageMediaKind.audio => 'Audio',
                },
                style: mutedStyle,
              ),
            },
        ],
      ),
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}

TextStyle? _emphasisStyle(PreviewEmphasis? emphasis) => switch (emphasis) {
  null => null,
  PreviewEmphasis.bold => const TextStyle(fontWeight: FontWeight.w600),
  PreviewEmphasis.italic => const TextStyle(fontStyle: FontStyle.italic),
  PreviewEmphasis.strikethrough => const TextStyle(
    decoration: TextDecoration.lineThrough,
  ),
  PreviewEmphasis.underline => const TextStyle(
    decoration: TextDecoration.underline,
  ),
};

/// Opens [link] as the thread view does: channels through [onChannelTap],
/// message and invite links through the dispatcher, files on the current
/// relay through the authenticated downloader, and other web links outside.
Future<void> _openLink(
  BuildContext context,
  WidgetRef ref,
  PreviewLink link,
  void Function(String channelId)? onChannelTap,
) async {
  final uri = Uri.parse(link.url);
  if (uri.scheme == 'buzz') {
    if (parseBuzzDeepLink(uri) case ChannelDeepLink(
      :final channelId,
    ) when onChannelTap != null) {
      onChannelTap(channelId);
    } else {
      ref.read(pendingDeepLinkProvider.notifier).open(uri);
    }
    return;
  }
  final auth = ref.read(mediaGetAuthServiceProvider);
  if (!auth.isRelayMediaUrl(link.url)) {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
    return;
  }
  try {
    await ref.read(openDownloadedFileProvider)(
      link.url,
      auth.headersFor(link.url),
      link.label,
    );
  } catch (_) {
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showFeedbackSnackBar(
      const SnackBar(content: Text('Could not open attachment')),
      kind: ToastKind.error,
    );
  }
}

/// The palette entries [content] names, so a large community palette does
/// not cost every row.
Map<String, String> _referencedCustomEmoji(
  String content,
  List<CustomEmoji> palette,
) {
  final referenced = {
    for (final match in _previewShortcodeScan.allMatches(content))
      match.group(1)!.toLowerCase(),
  };
  if (referenced.isEmpty) return const {};
  return {
    for (final emoji in palette)
      if (referenced.contains(emoji.shortcode)) emoji.shortcode: emoji.url,
  };
}

final _previewShortcodeScan = RegExp(
  r'(?=:([a-z0-9_-]+):)',
  caseSensitive: false,
);

part of '../channel_detail_page.dart';

IconData _markIcon(MarkKind kind) => switch (kind) {
  MarkKind.title => BuzzIcons.messageSquareText,
  MarkKind.relay => BuzzIcons.bot,
  MarkKind.mixed => BuzzIcons.stack2,
};

String _sender(WidgetRef ref, _Marks marks, String key) {
  if (key.toLowerCase() == marks.list.currentPubkey?.toLowerCase()) {
    return 'You';
  }
  // Ask for the visible profile and track its verified name.
  ref.read(userCacheProvider.notifier).get(key);
  return watchChannelIdentityLabel(ref, marks.list.channelId, key);
}

String _markTitle(WidgetRef ref, _Marks marks, TimelineMessage message) {
  final content = message.minimized!;
  final labels = watchChannelIdentityLabels(
    ref,
    marks.list.channelId,
    const [],
    linkedPubkeys: content.linkedKeys,
  );
  return content.titleWithLabels(labels);
}

String _author(TimelineMessage message) =>
    message.minimized!.relay?.agent ?? message.pubkey;

// Sliver padding is outside the list items' hit-test bounds. Reserve this
// much gutter inside each item so even the widest mark is fully tappable.
const _markInset = Grid.xxs;

Widget _insetMessage(Widget child) => Padding(
  padding: const EdgeInsets.only(left: _markInset),
  child: child,
);

// Only the mark uses the extra space. Keep its day divider, welcome and
// typing row aligned with ordinary messages.
Widget _messageColumn({required List<Widget> children}) => Column(
  crossAxisAlignment: CrossAxisAlignment.start,
  children: [
    for (final child in children)
      if (child is _MarkRow) child else _insetMessage(child),
  ],
);

class _MarkRow extends HookConsumerWidget {
  const _MarkRow({required this.marks, required this.group});
  final _Marks marks;
  final List<MainTimelineEntry> group;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = group.first.message.id;
    final node = useFocusNode(debugLabel: 'Minimized $id');
    useEffect(() {
      marks.focus[id] = node;
      return () {
        if (marks.focus[id] == node) marks.focus.remove(id);
      };
    }, [marks, id, node]);
    final latest = group.last.message;
    final name = _sender(ref, marks, _author(latest));
    final title = _markTitle(ref, marks, latest);
    final many = group.length > 1;
    final unread = ref.watch(
      _markReadStateProvider.select(
        (state) =>
            group.where((entry) => marks.unread(state, entry.message)).length,
      ),
    );
    final fresh = unread > 0;
    final label = many
        ? '${group.length} minimized messages${fresh ? ', $unread new' : ''}. Latest: $title, from $name'
        : '$name: $title${fresh ? ', new' : ''}';
    final thread = !many && marks.opensThread(group.single);
    void tap() {
      if (thread) {
        marks.thread(context, latest);
      } else {
        unawaited(marks.open(context, id));
      }
    }

    void hold() => many ? tap() : marks.actions(context, ref, latest);
    final held = useListenableSelector(
      marks.held,
      () => marks.run(marks.held.value)?.first.message.id == id,
    );
    final highlighted = useListenableSelector(
      marks.highlight,
      () => marks.run(marks.highlight.value)?.first.message.id == id,
    );
    final scale = MediaQuery.textScalerOf(context);
    final large = scale.scale(14) > 18.2;
    final colors = context.colors;
    final ink = fresh ? colors.onSurface : colors.onSurfaceVariant;
    final direct =
        marks.list.isDm &&
        ref.watch(confirmedConversationPairProvider(marks.list.channelId)) !=
            null;
    final height = defaultTargetPlatform == TargetPlatform.android
        ? 48.0
        : 44.0;
    final style = context.textTheme.bodyMedium!.copyWith(
      fontSize: 14,
      height: 1.28,
      color: ink,
      letterSpacing: -0.2,
      fontWeight: fresh ? FontWeight.w600 : FontWeight.w400,
    );
    final badge = Row(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: direct
          ? MainAxisAlignment.start
          : MainAxisAlignment.center,
      children: [
        Icon(
          _markIcon(markKind(group)),
          color: colors.onSurfaceVariant,
          size: min(scale.scale(17), 23),
        ),
        if (many)
          Padding(
            padding: EdgeInsets.only(
              left: Grid.quarter,
              right: direct ? Grid.half : 0,
            ),
            child: Text(
              markCount(group.length),
              textScaler: scale.clamp(maxScaleFactor: 1.2),
              style: style.copyWith(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
      ],
    );
    // Center the whole badge in a slot extending equally beyond the avatar
    // on both sides. A wider count expands the slot from its fixed left edge.
    const center = _markInset + messageAvatarSize / 2;
    final lead = ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: direct
            ? (many ? Grid.xl : Grid.md)
            : _markInset + messageAvatarSize + messageAvatarContentGap,
      ),
      child: direct
          ? badge
          : Align(
              alignment: Alignment.centerLeft,
              widthFactor: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Grid.half),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 2 * (center - Grid.half),
                  ),
                  child: badge,
                ),
              ),
            ),
    );
    final row = Semantics(
      key: ValueKey('minimized-$id'),
      container: true,
      button: true,
      label: label,
      onTap: tap,
      onLongPress: hold,
      excludeSemantics: true,
      child: Material(
        color: highlighted
            ? colors.primary.withValues(alpha: 0.14)
            : held
            ? colors.surfaceContainer
            : Colors.transparent,
        borderRadius: BorderRadius.circular(Radii.chip),
        child: InkWell(
          focusNode: node,
          onTap: tap,
          onLongPress: hold,
          borderRadius: BorderRadius.circular(Radii.chip),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: large ? 2 * scale.scale(14) * 1.28 + Grid.xs : height,
            ),
            child: Padding(
              padding: EdgeInsets.only(
                right: large ? Grid.half : Grid.twelve,
                top: large ? Grid.xxs : 0,
                bottom: large ? Grid.xxs : 0,
              ),
              child: Row(
                children: [
                  lead,
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '$name · ',
                            style: style.copyWith(
                              fontWeight: FontWeight.w400,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          TextSpan(text: title),
                        ],
                      ),
                      style: style,
                      overflow: TextOverflow.ellipsis,
                      maxLines: large ? 2 : 1,
                      strutStyle: StrutStyle.fromTextStyle(style),
                    ),
                  ),
                  if (thread)
                    Icon(
                      BuzzIcons.chevronRight,
                      size: 16,
                      color: colors.onSurfaceVariant,
                    ),
                  if (fresh) ...[
                    if (many)
                      Padding(
                        padding: const EdgeInsets.only(left: Grid.xxs),
                        child: Text(
                          '$unread new',
                          maxLines: 1,
                          style: style.copyWith(
                            fontSize: 13,
                            color: colors.onSurfaceVariant,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    const SizedBox(width: Grid.half),
                    DecoratedBox(
                      key: ValueKey('minimized-unread-$id'),
                      decoration: BoxDecoration(
                        color: colors.primary,
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox.square(dimension: 7),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return direct ? _insetMessage(row) : row;
  }
}

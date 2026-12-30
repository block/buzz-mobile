part of '../channel_detail_page.dart';

IconData _markIcon(MarkKind kind) => switch (kind) {
  MarkKind.title => BuzzIcons.messageSquareText,
  MarkKind.relay => BuzzIcons.bot,
  MarkKind.mixed => BuzzIcons.stack2,
};

String _sender(WidgetRef ref, _Marks marks, String key) {
  if (key == marks.list.currentPubkey) return 'You';
  // Ask for the visible profile and track its verified name.
  ref.read(userCacheProvider.notifier).get(key);
  return watchChannelIdentityLabel(ref, marks.list.channelId, key);
}

String _author(TimelineMessage message) =>
    message.minimized!.relay?.agent ?? message.pubkey;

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
    final title = latest.minimized!.title;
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
      () => marks.highlight.value == id,
    );
    final scale = MediaQuery.textScalerOf(context);
    final large = scale.scale(14) > 18.2;
    final colors = context.colors;
    final ink = fresh ? colors.onSurface : colors.onSurfaceVariant;
    final direct =
        marks.list.isDm &&
        ref.watch(confirmedConversationPairProvider(marks.list.channelId)) !=
            null;
    final iconWidth = direct ? Grid.sm : messageAvatarSize;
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
    return Semantics(
      key: ValueKey('minimized-$id'),
      container: true,
      button: true,
      label: label,
      onTap: tap,
      onLongPress: hold,
      excludeSemantics: true,
      child: Material(
        color: highlighted && thread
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
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      minWidth: direct
                          ? (many ? Grid.xl : Grid.md)
                          : messageAvatarSize + Grid.sm + Grid.quarter,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: iconWidth,
                          child: Icon(
                            _markIcon(markKind(group)),
                            color: colors.onSurfaceVariant,
                            size: min(scale.scale(17), 23),
                          ),
                        ),
                        if (many)
                          Padding(
                            padding: const EdgeInsets.only(right: Grid.half),
                            child: Text(
                              markCount(group.length),
                              textScaler: scale.clamp(maxScaleFactor: 1.2),
                              style: style.copyWith(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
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
  }
}

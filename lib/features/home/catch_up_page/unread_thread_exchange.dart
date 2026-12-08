part of '../catch_up_page.dart';

class _UnreadThreadExchange extends HookConsumerWidget {
  const _UnreadThreadExchange({
    required this.replies,
    required this.item,
    required this.cachedPreview,
    required this.avatar,
    required this.openThread,
    required this.openReply,
    required this.reactionBubble,
  });
  final List<NostrEvent> replies;
  final CatchUpEntry item;
  final bool cachedPreview;
  final ValueChanged<String> openThread;
  final ValueChanged<NostrEvent> openReply;
  final Widget Function(String author, {required double size}) avatar;
  final _BubbleBuilder reactionBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cached = _HomeVisibility.cachedOf(context);
    final avatarSize = _cardMessageAvatarSize(context);
    final openerAvatar = useMemoized(GlobalKey.new);
    final nextAvatar = useMemoized(GlobalKey.new);
    final countRow = useMemoized(GlobalKey.new);
    final me = ref.watch(myPubkeyProvider);
    final palette = ChatColors.of(context);
    Color bubbleFill(String author) =>
        author == me ? palette.outgoing : context.colors.surface;
    Widget message(NostrEvent event, {bool opener = false, Key? avatarKey}) {
      final author = event.pubkey;
      final at = event.createdAt;
      final own = author == me;
      final fill = bubbleFill(author);
      final ink = own ? palette.foreground : context.colors.onSurface;
      final card = reactionBubble(
        item.channel.id,
        event,
        (bottomInset, effective) => Container(
          padding: EdgeInsets.fromLTRB(
            messageBubbleHorizontalInset,
            Grid.twelve,
            messageBubbleHorizontalInset,
            Grid.twelve + bottomInset,
          ),
          decoration: BoxDecoration(
            color: fill,
            borderRadius: _messageBubbleCorners,
          ),
          child: _ExpandableHomeCard(
            color: fill,
            previewHeight: opener
                ? 2 *
                      MediaQuery.textScalerOf(
                        context,
                      ).scale(messageBodyTextStyle.fontSize!) *
                      messageBodyTextStyle.height!
                : null,
            controlColor: own ? ink : null,
            child: _CardMessage(
              effective.content,
              channelId: item.channel.id,
              tags: effective.tags,
              own: own,
              style: messageBodyTextStyle.copyWith(color: ink),
            ),
          ),
        ),
        avatarGutter: avatarSize + Grid.xxs,
        wrapMessage: (bubble) => Row(
          mainAxisSize: opener ? MainAxisSize.min : MainAxisSize.max,
          textDirection: own ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox.square(
              dimension: avatarSize,
              key: avatarKey,
              child: avatar(author, size: avatarSize),
            ),
            const SizedBox(width: Grid.xxs),
            Flexible(
              child: Column(
                crossAxisAlignment: own
                    ? CrossAxisAlignment.end
                    : CrossAxisAlignment.start,
                children: [
                  _CardByline(author: author, at: at),
                  bubble,
                ],
              ),
            ),
          ],
        ),
      );
      return opener
          ? Align(
              alignment: own ? Alignment.centerRight : Alignment.centerLeft,
              child: card,
            )
          : card;
    }

    final replyWidgets = <Widget>[
      for (final (index, reply) in replies.indexed) ...[
        if (index > 0) const SizedBox(height: Grid.twelve),
        GestureDetector(
          key: ValueKey(('unread-reply', reply.id)),
          behavior: HitTestBehavior.opaque,
          onTap: () => openReply(reply),
          child: message(reply, avatarKey: index == 0 ? nextAvatar : null),
        ),
      ],
    ];
    return _VisibleHomeValue<NostrEvent?>(
      key: ValueKey((item.channel.id, item.replyRootId)),
      initial: null,
      requireCurrentRoute: true,
      read: (ref) => cached
          ? null
          : cachedPreview
          ? ref.watch(
              channelThreadPreviewParentProvider((
                channelId: item.channel.id,
                messageId: item.replyRootId,
              )),
            )
          : ref
                .watch(
                  catchUpParentProvider((
                    channelId: item.channel.id,
                    messageId: item.replyRootId,
                  )),
                )
                .value,
      builder: (loaded) {
        final opener =
            loaded ??
            (item.section == 'Mentions' && item.messageId == item.replyRootId
                ? _recapEvent(item)
                : null);
        if (opener != null) {
          ref.read(userCacheProvider.notifier).requestLinked([opener.pubkey]);
        }
        final omittedUnread = item.channelMessages.length > replies.length;
        return Column(
          children: [
            if (opener == null && omittedUnread)
              TextButton(
                onPressed: () => openThread(item.replyRootId),
                child: const Text('See all replies'),
              ),
            if (opener != null && replies.isEmpty)
              message(opener, opener: true),
            if (opener != null && replies.isNotEmpty)
              _UnreadReplyCount(
                item: item,
                omittedUnread: omittedUnread,
                openerWidget: message(
                  opener,
                  opener: true,
                  avatarKey: openerAvatar,
                ),
                openerAvatar: openerAvatar,
                next: replyWidgets.first,
                cachedPreview: cachedPreview,
                countRow: countRow,
                nextAvatar: nextAvatar,
                opener: opener,
                own: opener.pubkey == me,
                onPressed: () => openThread(opener.id),
              ),
            ...replyWidgets.skip(opener == null ? 0 : 1),
          ],
        );
      },
    );
  }
}

class _ThreadLoopPainter extends CustomPainter {
  const _ThreadLoopPainter(
    this.color,
    this.own,
    this.openerAvatar,
    this.countRow,
    this.nextAvatar,
  );
  final GlobalKey openerAvatar;
  final GlobalKey countRow;
  final GlobalKey nextAvatar;
  final Color color;
  final bool own;

  @override
  void paint(Canvas canvas, Size size) {
    RenderBox? anchor(GlobalKey key) {
      final element = key.currentContext;
      if (element is! RenderObjectElement) return null;
      final box = element.renderObject;
      return box is RenderBox && box.attached && box.hasSize ? box : null;
    }

    final row = anchor(countRow);
    final avatar = anchor(nextAvatar);
    final upper = anchor(openerAvatar);
    if (row == null || avatar == null || upper == null) return;
    final painter = countRow.currentContext!
        .findAncestorRenderObjectOfType<RenderCustomPaint>();
    if (painter == null || !painter.attached || !painter.hasSize) return;
    final rowTop = row.localToGlobal(Offset.zero, ancestor: painter).dy;
    final upperEdge = upper.localToGlobal(
      Offset(0, upper.size.height),
      ancestor: painter,
    );
    final lowerEdge = avatar.localToGlobal(Offset.zero, ancestor: painter);
    final start = upperEdge.dy;
    final end = (upperEdge.dx - lowerEdge.dx).abs() < 1
        ? lowerEdge.dy
        : rowTop + row.size.height;
    canvas.save();
    if (own) {
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }
    canvas.translate(upper.size.width / 2 - 4, 0);
    const strokeWidth = 2.5;
    final inset = math.min(8 + strokeWidth / 2, (end - start) / 5);
    final radius = math.min(12.0, (end - start - 2 * inset) / 2);
    final loopCenter = rowTop + row.size.height / 2;
    final path = Path()
      ..moveTo(4, start + inset)
      ..lineTo(4, loopCenter - radius)
      ..cubicTo(
        4,
        loopCenter - radius / 6,
        8,
        loopCenter + radius / 2,
        15,
        loopCenter + radius / 2,
      )
      ..cubicTo(
        24,
        loopCenter + radius / 2,
        24,
        loopCenter - radius / 2,
        15,
        loopCenter - radius / 2,
      )
      ..cubicTo(
        8,
        loopCenter - radius / 2,
        4,
        loopCenter + radius / 6,
        4,
        loopCenter + radius,
      )
      ..lineTo(4, end - inset);
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = strokeWidth,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ThreadLoopPainter old) => true;
}

class _UnreadReplyCount extends StatelessWidget {
  const _UnreadReplyCount({
    required this.item,
    required this.cachedPreview,
    required this.opener,
    required this.own,
    required this.onPressed,
    required this.omittedUnread,
    required this.openerWidget,
    required this.openerAvatar,
    required this.next,
    required this.countRow,
    required this.nextAvatar,
  });
  final CatchUpEntry item;
  final bool cachedPreview;
  final NostrEvent opener;
  final bool own;
  final VoidCallback onPressed;
  final bool omittedUnread;
  final Widget openerWidget;
  final Widget next;
  final GlobalKey openerAvatar;
  final GlobalKey countRow;
  final GlobalKey nextAvatar;

  @override
  Widget build(BuildContext context) {
    final cached = _HomeVisibility.cachedOf(context);
    return _VisibleHomeValue<ThreadSummary?>(
      initial: null,
      requireCurrentRoute: true,
      // Channel windows serve stream messages only, so forum openers skip the
      // lookup and show View thread.
      read: (ref) {
        if (cached ||
            omittedUnread ||
            opener.id != item.replyRootId ||
            !EventKind.channelWindowPageKinds.contains(opener.kind)) {
          return null;
        }
        final provider = homeThreadSummaryProvider((
          channelId: item.channel.id,
          messageId: opener.id,
          createdAt: opener.createdAt,
          newestReply: item.channelMessages.last.id,
        ));
        if (cachedPreview && !ref.exists(provider)) return null;
        return ref.watch(provider).value;
      },
      builder: (summary) {
        final count = (summary?.replyCount ?? 0) - item.channelMessages.length;
        if (!omittedUnread &&
            summary != null &&
            !summary.isCountPending &&
            !summary.isLowerBound &&
            count <= 0) {
          return Column(
            children: [
              openerWidget,
              const SizedBox(height: Grid.twelve),
              next,
            ],
          );
        }
        final showLoop =
            omittedUnread || (count > 0 && summary?.isCountPending == false);
        final label = showLoop ? 'See all replies' : 'View thread';
        return CustomPaint(
          painter: showLoop
              ? _ThreadLoopPainter(
                  Color.lerp(
                    context.colors.surface,
                    context.colors.onSurface,
                    0.08,
                  )!,
                  own,
                  openerAvatar,
                  countRow,
                  nextAvatar,
                )
              : null,
          child: Column(
            children: [
              openerWidget,
              Padding(
                key: countRow,
                padding: EdgeInsets.symmetric(
                  horizontal:
                      _cardMessageAvatarSize(context) +
                      Grid.xxs +
                      messageBubbleHorizontalInset,
                ),
                child: Align(
                  alignment: own ? Alignment.centerRight : Alignment.centerLeft,
                  child: TextButton(
                    onPressed: onPressed,
                    style: TextButton.styleFrom(
                      minimumSize: const Size(44, 44),
                      padding: EdgeInsets.zero,
                      alignment: own
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                    ),
                    child: Text(label),
                  ),
                ),
              ),
              next,
            ],
          ),
        );
      },
    );
  }
}

class _PreviewAuthors extends StatelessWidget {
  const _PreviewAuthors({
    required this.authors,
    required this.size,
    required this.avatar,
  });
  final List<String> authors;
  final double size;
  final Widget Function(String author, {required double size}) avatar;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: authors.isEmpty
        ? SizedBox.square(dimension: size)
        : authors.length == 1
        ? avatar(authors.first, size: size)
        : TypingAvatarCluster(
            count: authors.length,
            compactSize: size,
            avatars: {
              for (final author in authors) author: avatar(author, size: size),
            },
          ),
  );
}

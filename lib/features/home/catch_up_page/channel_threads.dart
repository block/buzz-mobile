part of '../catch_up_page.dart';

/// The unread conversations behind a channel's Threads row in Messages.
class ChannelThreadsPage extends ConsumerWidget {
  const ChannelThreadsPage({
    super.key,
    required this.channelId,
    this.onGoToChannel,
  });
  final String channelId;
  final VoidCallback? onGoToChannel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cards = ref.watch(channelThreadCardsProvider(channelId));
    final current = ModalRoute.isCurrentOf(context) == true;
    final ready =
        ref.watch(channelsProvider.select((state) => state.hasValue)) &&
        ref.watch(readStateProvider.select((state) => state.isReady));
    final theme = Theme.of(context);
    final colors = _catchUpColors(theme);
    final strokeColor = context.colors.surface;
    return FrostedScaffold(
      useUtilitySurfaceTheme: theme.brightness == Brightness.light,
      backgroundColor: colors.background,
      appBar: const FrostedAppBar(
        title: Text('Threads'),
        nativeTitle: 'Threads',
      ),
      body: cards.isEmpty && ready
          ? SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: Grid.gutter),
                child: Center(
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _caughtUpHeadline,
                          style: _catchUpHeading(
                            context,
                          ).copyWith(fontSize: 22),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: Grid.half),
                        Text(
                          'No unread threads',
                          style: _catchUpEmptyBody(context),
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: Grid.md),
                        _SecondaryButton(
                          label: 'Go to channel',
                          backgroundColor: theme.brightness == Brightness.light
                              ? Colors.white
                              : colors.card,
                          onPressed:
                              onGoToChannel ??
                              () => Navigator.pop(context, true),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          : _HomeVisibility(
              visible: current,
              child: ListView.builder(
                padding: EdgeInsets.fromLTRB(
                  Grid.gutter,
                  frostedAppBarHeight(context) + Grid.half,
                  Grid.gutter,
                  MediaQuery.paddingOf(context).bottom + Grid.half,
                ),
                scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                itemCount: cards.length,
                itemBuilder: (context, index) {
                  final card = cards[index];
                  return _FeedCard(
                    key: ValueKey(card.id),
                    item: card,
                    strokeColor: strokeColor,
                    cardColor: colors.card,
                    openOnStack: true,
                  );
                },
              ),
            ),
    );
  }
}

part of '../thread_detail_page.dart';

/// A thread's page. [channelTimeline] is the page it was opened over when that
/// page shows the thread's channel, so the title returns there.
class ThreadPageRoute<T> extends ConversationPageRoute<T> {
  ThreadPageRoute({required super.builder, this.channelTimeline});

  final Route<Object?>? channelTimeline;
}

/// Opens [thread] over the page at [context].
Future<void> pushThreadPage(BuildContext context, ThreadDetailPage thread) {
  final below = ModalRoute.of(context);
  final overChannel = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(openChannelRoutesProvider).showsTimeline(thread.channelId, below);
  return Navigator.of(context).push(
    ThreadPageRoute<void>(
      builder: (_) => thread,
      channelTimeline: overChannel ? below : null,
    ),
  );
}

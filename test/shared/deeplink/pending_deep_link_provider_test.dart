import 'package:buzz/shared/deeplink/deep_link.dart';
import 'package:buzz/shared/deeplink/pending_deep_link_provider.dart';
import 'package:buzz/shared/push/push_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

void main() {
  setUp(() {
    PendingDeepLinkNotifier.debugUriStreamOverride = const Stream.empty();
    pendingPushNotificationLink.value = null;
  });

  tearDown(() {
    PendingDeepLinkNotifier.debugUriStreamOverride = null;
    pendingPushNotificationLink.value = null;
  });

  test('unsupported callback does not log its code or state', () {
    final messages = <String?>[];
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) => messages.add(message);
    addTearDown(() => debugPrint = previous);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container
        .read(pendingDeepLinkProvider.notifier)
        .open(Uri.parse('buzz://auth?code=secret-code&state=secret-state'));
    expect(container.read(pendingDeepLinkProvider), isNull);
    expect(messages.join(), isNot(contains('secret-code')));
    expect(messages.join(), isNot(contains('secret-state')));
    expect(messages, isNotEmpty);
  });

  test('equal external links keep their order around repeated taps', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final notifier = container.read(pendingDeepLinkProvider.notifier);
    final uri = Uri.parse(
      'buzz://channel/580ca78b-9dae-46f3-8854-bd671853ba32',
    );
    final tap = parseChannelDeepLink(uri)!;
    notifier.open(uri);
    notifier.openRelayTap(tap);
    notifier.open(uri);
    expect(container.read(pendingDeepLinkProvider), isNot(same(tap)));
    notifier.consume();
    expect(container.read(pendingDeepLinkProvider), same(tap));
    notifier.openRelayTap(parseChannelDeepLink(uri)!);
    notifier.consume();
    expect(container.read(pendingDeepLinkProvider), tap);
    notifier.consume();
    expect(container.read(pendingDeepLinkProvider), isNull);
  });

  test('parks and consumes a native notification message link', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(container.read(pendingDeepLinkProvider), isNull);

    const link = MessageDeepLink(
      communityId: 'community-id',
      channelId: 'channel-id',
      messageId: 'event-id',
    );
    pendingPushNotificationLink.value = link;
    await pumpEventQueue();

    expect(container.read(pendingDeepLinkProvider), link);
    container.read(pendingDeepLinkProvider.notifier).consume();
    expect(container.read(pendingDeepLinkProvider), isNull);
    expect(pendingPushNotificationLink.value, isNull);
  });

  test('preserves a cold-start target present before provider build', () {
    const link = MessageDeepLink(
      communityId: 'community-id',
      channelId: 'channel-id',
      messageId: 'event-id',
    );
    pendingPushNotificationLink.value = link;
    final container = ProviderContainer();
    addTearDown(container.dispose);

    expect(container.read(pendingDeepLinkProvider), link);
  });
}

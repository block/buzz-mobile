import 'package:buzz/shared/push/push_subscription.dart';
import 'package:buzz/shared/push/push_wake_eligibility.dart';
import 'package:buzz/shared/relay/nostr_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  NostrEvent message(List<List<String>> tags) => NostrEvent(
    id: '0' * 64,
    pubkey: 'b' * 64,
    createdAt: 1,
    kind: 9,
    tags: tags,
    content: 'hi',
    sig: '0' * 128,
  );

  test('the DM scope matches channel messages and leaves DMs to the relay', () {
    final filter = BuzzPushFilter(
      kinds: buzzPushChannelKinds,
      channelTypes: buzzPushDmChannelTypes,
    );

    expect(
      pushFilterMatches(
        filter,
        message([
          ['h', '123e4567-e89b-42d3-a456-426614174000'],
        ]),
      ),
      isTrue,
    );
    expect(pushFilterMatches(filter, message([])), isFalse);
  });
}

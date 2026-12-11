import 'package:buzz/features/channels/channel.dart';
import 'package:buzz/features/channels/message_mention_pubkeys.dart';
import 'package:flutter_test/flutter_test.dart';

const _self = 'self';
const _agent = 'agent';
const _human = 'human';

bool _isAgent(String pubkey) => pubkey == _agent;

void main() {
  test('implicitly addresses only the DM recipients that are agents', () {
    expect(
      messageMentionPubkeys(
        channel: _channel(
          type: 'dm',
          participantPubkeys: const [_self, _agent, _human],
        ),
        senderPubkey: _self,
        explicitMentions: const [],
        dmRecipientPubkeys: const [_agent, _human],
        isAgent: _isAgent,
      ),
      [_agent],
    );
  });

  test('preserves and deduplicates explicit mentions with DM recipients', () {
    expect(
      messageMentionPubkeys(
        channel: _channel(
          type: 'dm',
          participantPubkeys: const [_self, _agent, _human],
        ),
        senderPubkey: _self,
        explicitMentions: const [_human, _agent],
        dmRecipientPubkeys: const [_agent],
        isAgent: _isAgent,
      ),
      [_human, _agent],
    );
  });

  test('a human DM partner is tagged only by a typed mention', () {
    final dm = _channel(type: 'dm', participantPubkeys: const [_self, _human]);
    expect(
      messageMentionPubkeys(
        channel: dm,
        senderPubkey: _self,
        explicitMentions: const [],
        dmRecipientPubkeys: const [_human],
        isAgent: _isAgent,
      ),
      isEmpty,
    );
    expect(
      messageMentionPubkeys(
        channel: dm,
        senderPubkey: _self,
        explicitMentions: const [_human],
        dmRecipientPubkeys: const [_human],
        isAgent: _isAgent,
      ),
      [_human],
    );
  });

  test('does not address ordinary channel members', () {
    expect(
      messageMentionPubkeys(
        channel: _channel(
          type: 'stream',
          participantPubkeys: const [_self, _agent],
        ),
        senderPubkey: _self,
        explicitMentions: const [],
        dmRecipientPubkeys: const [_agent],
        isAgent: _isAgent,
      ),
      isEmpty,
    );
  });
}

Channel _channel({
  required String type,
  required List<String> participantPubkeys,
}) => Channel(
  id: 'channel',
  name: 'Conversation',
  channelType: type,
  visibility: 'private',
  description: '',
  createdBy: _self,
  createdAt: DateTime(2025),
  memberCount: participantPubkeys.length,
  participantPubkeys: participantPubkeys,
  isMember: true,
);

import 'package:buzz/features/channels/message_mention_pubkeys.dart';
import 'package:buzz/shared/profile/user_profile.dart';
import 'package:flutter_test/flutter_test.dart';

const _self = 'self';
const _agent = 'agent';
const _human = 'human';

final _profiles = {
  _agent: const UserProfile(pubkey: _agent, ownerPubkey: _human),
  _human: const UserProfile(pubkey: _human),
};

void main() {
  test('implicitly addresses only the DM partners that are agents', () {
    expect(
      messageMentionPubkeys(
        senderPubkey: _self,
        explicitMentions: const [],
        dmPartners: const [_self, _agent, _human],
        profiles: _profiles,
      ),
      [_agent],
    );
    // An agent known from the directory without a cached profile.
    expect(
      messageMentionPubkeys(
        senderPubkey: _self,
        explicitMentions: const [],
        dmPartners: const [_agent, _human],
        knownAgentPubkeys: const {_agent},
        profiles: {_human: _profiles[_human]!},
      ),
      [_agent],
    );
  });

  test('keeps explicit mentions first and deduplicates DM partners', () {
    expect(
      messageMentionPubkeys(
        senderPubkey: _self,
        explicitMentions: const [_human, _agent],
        dmPartners: const [_agent],
        profiles: _profiles,
      ),
      [_human, _agent],
    );
  });

  test('a known human DM partner is tagged only by a typed mention', () {
    expect(
      messageMentionPubkeys(
        senderPubkey: _self,
        explicitMentions: const [],
        dmPartners: const [_human],
        profiles: _profiles,
      ),
      isEmpty,
    );
    expect(
      messageMentionPubkeys(
        senderPubkey: _self,
        explicitMentions: const [_human],
        dmPartners: const [_human],
        profiles: _profiles,
      ),
      [_human],
    );
  });

  test('in a group DM with an unknown partner, the agent and the unknown '
      'are tagged and the known person is not', () {
    expect(
      messageMentionPubkeys(
        senderPubkey: _self,
        explicitMentions: const [],
        dmPartners: const [_human, _agent, 'stranger'],
        profiles: _profiles,
      ),
      [_agent, 'stranger'],
    );
  });

  test('outside a DM, addresses only explicit mentions', () {
    expect(
      messageMentionPubkeys(
        senderPubkey: _self,
        explicitMentions: const [],
        profiles: const {},
      ),
      isEmpty,
    );
  });
}

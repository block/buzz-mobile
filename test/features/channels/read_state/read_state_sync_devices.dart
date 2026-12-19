part of 'read_state_sync_test.dart';

extension on _SyncFixture {
  void devicesTests() {
    test(
      'viewport marks save without rewriting the journal and survive restart',
      () async {
        final store = await recordJournalWrites();
        final phone = localDevice(prefs);
        await pumpEventQueue();
        final journalKey = prefs.getKeys().singleWhere(
          (key) => key.startsWith('buzz.nip-rs.journal.v1:'),
        );
        final sideKey = journalKey.replaceFirst('.v1:', '.v1.reads:');
        final journalBefore = prefs.getString(journalKey);
        var fullWrites = 0;
        store.onJournal = (raw) async {
          if (raw.startsWith('{"v":')) fullWrites++;
        };
        final marks = {
          channel: clock,
          for (final index in [1, 2, 3]) msgContextKey('message-$index'): clock,
        };
        for (final MapEntry(:key, :value) in marks.entries) {
          phone.markContextRead(key, value, fromReadingDwell: true);
          await pumpEventQueue();
        }
        // Reopen from the persistent store rather than the SharedPreferences cache.
        SharedPreferences.resetStatic();
        prefs = await SharedPreferences.getInstance();
        final reopened = localDevice(prefs);
        expect(fullWrites, 0);
        expect(prefs.getString(journalKey), journalBefore);
        expect(reopened.effectiveContexts, marks);

        expect(
          localDevice(
            prefs,
            relayUrl: 'https://other.example',
          ).effectiveContexts,
          isEmpty,
        );
        expect(
          localDevice(prefs, identity: nostr.Keys.generate()).effectiveContexts,
          isEmpty,
        );
        await pumpEventQueue();

        final side = prefs.getString(sideKey)!;
        store.fail = true;
        await reopened.flush(foldViewportReads: true);
        await prefs.reload();
        expect(prefs.getString(journalKey), journalBefore);
        expect(prefs.getString(sideKey), side);

        store.fail = false;
        final writesBeforeRetry = fullWrites;
        final retryMark = msgContextKey('after-failed-fold');
        marks[retryMark] = clock + 1;
        // A reads-only save on this same writer must retry the failed full save.
        reopened.markContextRead(retryMark, clock + 1, fromReadingDwell: true);
        await pumpEventQueue();
        expect(fullWrites, writesBeforeRetry + 1);
        expect(prefs.getString(sideKey), isNull);
        final folded = prefs.getString(journalKey);
        final foldedGeneration =
            (jsonDecode(folded!) as Map)['readsGen'] as int;
        expect(
          foldedGeneration,
          greaterThan((jsonDecode(side) as Map)['gen'] as int),
        );
        expect((jsonDecode(folded) as Map)['local'], {channel: clock});

        // A kill after the full save can leave a stale side record behind.
        // Inject an unrelated frontier to make a mismatched replay observable.
        for (final leftover in [
          jsonEncode({
            'gen': foldedGeneration - 1,
            'reads': {'stale': clock},
          }),
          '{"gen":',
          side,
          jsonEncode({
            'gen': foldedGeneration,
            'reads': {channel: clock - 1},
          }),
        ]) {
          await prefs.setString(sideKey, leftover);
          SharedPreferences.resetStatic();
          prefs = await SharedPreferences.getInstance();
          final recovered = localDevice(prefs);
          expect(recovered.effectiveContexts, marks);
          await recovered.flush(foldViewportReads: true);
          expect(prefs.getString(sideKey), isNull);
        }
      },
    );

    test(
      'a fenced viewport save hands off its unsaved read to the new writer',
      () async {
        await recordJournalWrites();
        final phone = localDevice(prefs);
        await pumpEventQueue();

        phone.markContextRead(channel, clock, fromReadingDwell: true);
        phone.dispose(flushPending: false);
        final successor = localDevice(prefs);
        expect(successor.getEffectiveTimestamp(channel), clock);
        await pumpEventQueue();

        SharedPreferences.resetStatic();
        prefs = await SharedPreferences.getInstance();
        expect(localDevice(prefs).getEffectiveTimestamp(channel), clock);
      },
    );

    test(
      'an open session folds a viewport record that exceeds its cap',
      () async {
        await recordJournalWrites();
        final phone = localDevice(prefs);
        await pumpEventQueue();

        for (var i = 0; i < 512; i++) {
          phone.markContextRead(
            msgContextKey('mark-$i'),
            clock,
            fromReadingDwell: true,
          );
        }
        await pumpEventQueue();
        expect(
          prefs.getKeys().any((key) => key.contains('.v1.reads:')),
          isTrue,
        );
        phone.markContextRead(
          msgContextKey('overflow'),
          clock,
          fromReadingDwell: true,
        );
        await pumpEventQueue();
        expect(
          prefs.getKeys().any((key) => key.contains('.v1.reads:')),
          isFalse,
        );
        SharedPreferences.resetStatic();
        prefs = await SharedPreferences.getInstance();
        expect(localDevice(prefs).effectiveContexts, hasLength(513));
      },
    );

    test(
      'publish waits for a pending viewport write and skips idle saves',
      () async {
        final store = await recordJournalWrites();
        final phone = await device('phone');
        await pumpEventQueue();
        final writing = Completer<void>();
        final release = Completer<void>();
        addTearDown(() {
          if (!release.isCompleted) release.complete();
        });
        var fullWrites = 0;
        store.onJournal = (raw) async {
          final record = jsonDecode(raw) as Map;
          if (record.containsKey('v')) fullWrites++;
          if (record['reads'] case final Map reads
              when reads[channel] == clock && !writing.isCompleted) {
            writing.complete();
            await release.future;
          }
        };
        final fetchesBefore = relay.fetches;
        phone.markContextRead(channel, clock, fromReadingDwell: true);
        final publishing = phone.flush();
        await writing.future.timeout(const Duration(seconds: 2));
        expect(relay.fetches, fetchesBefore);
        expect(relay.retained, isEmpty);
        expect(fullWrites, 0);

        release.complete();
        await publishing;
        expect(readStateBlobs(), [
          {channel: clock},
        ]);
        final writesAfterPublish = fullWrites;
        await phone.flush();
        expect(fullWrites, writesAfterPublish);
      },
    );

    test(
      'a side record left from before a rollback never matches a later save',
      () async {
        final store = await recordJournalWrites();
        localDevice(prefs).markContextRead(channel, clock);
        await pumpEventQueue();
        final journalKey = journalKeyOf(prefs);
        final sideKey = journalKey.replaceFirst('.v1:', '.v1.reads:');
        // What an older build leaves: a journal without `readsGen`, beside the
        // newer build's unfolded generation-1 read.
        final legacy = jsonDecode(prefs.getString(journalKey)!) as Map;
        legacy.remove('readsGen');
        await prefs.setString(journalKey, jsonEncode(legacy));
        await prefs.setString(
          sideKey,
          jsonEncode({
            'gen': 1,
            'reads': {channel: clock + 60},
          }),
        );
        store.failRemove = true;
        await reopenPrefs();
        final upgraded = localDevice(prefs);
        expect(upgraded.getEffectiveTimestamp(channel), clock);
        await pumpEventQueue();
        upgraded.dispose(flushPending: false);

        await reopenPrefs();
        expect(prefs.getString(sideKey), isNotNull);
        expect(
          (jsonDecode(prefs.getString(journalKey)!) as Map)['readsGen'],
          isNot(1),
        );
        expect(localDevice(prefs).getEffectiveTimestamp(channel), clock);
      },
    );

    test('pause saves viewport reads before a slow relay answers', () async {
      await recordJournalWrites();
      final phone = await device('phone');
      await pumpEventQueue();
      final reply = msgContextKey('reply');
      phone.markContextRead(channel, clock, fromReadingDwell: true);
      phone.markContextRead(reply, clock, fromReadingDwell: true);
      await pumpEventQueue();
      final snapshot = Completer<void>();
      addTearDown(() {
        if (!snapshot.isCompleted) snapshot.complete();
      });
      relay.hold = snapshot.future;

      final pausing = phone.flush(foldViewportReads: true);
      await pumpEventQueue();
      await reopenPrefs();
      final journalKey = journalKeyOf(prefs);
      final observed =
          (jsonDecode(prefs.getString(journalKey)!) as Map)['observed'] as Map;
      expect(observed, containsPair(channel, clock));
      expect(observed, containsPair(reply, clock));
      expect(
        prefs.getString(journalKey.replaceFirst('.v1:', '.v1.reads:')),
        isNull,
      );

      snapshot.complete();
      await pausing;
    });

    test('pause retries a failed viewport fold', () async {
      final store = await recordJournalWrites();
      final phone = localDevice(prefs);
      await pumpEventQueue();
      phone.markContextRead(channel, clock, fromReadingDwell: true);
      await pumpEventQueue();
      store.fail = true;
      store.onJournal = (raw) async {
        if (raw.startsWith('{"v":')) store.fail = false;
      };

      await phone.flush(foldViewportReads: true);
      await reopenPrefs();
      final journal = jsonDecode(prefs.getString(journalKeyOf(prefs))!) as Map;
      expect(journal['observed'], containsPair(channel, clock));
    });

    test('whole-channel mark unread round-trips between devices', () async {
      final phone = await device('phone');
      final desktop = await device('desktop');
      phone.markContextRead(channel, clock - 100);
      await sync(phone, desktop);

      expect(phone.markChannelUnread(channel), isTrue);
      await sync(phone, desktop);
      expect(desktop.activeChannelOverrides, {channel});

      // A clear that moves no frontier still syncs, through the counter.
      desktop.clearChannelOverride(channel);
      await sync(desktop, phone);
      expect(phone.activeChannelOverrides, isEmpty);
      expect(phone.getEffectiveTimestamp(channel), clock - 100);
    });

    test('an explicit channel read clears the synced manual unread', () async {
      final phone = await device('phone');
      final desktop = await device('desktop');
      phone.markContextRead(channel, clock - 100);
      expect(phone.markChannelUnread(channel), isTrue);
      await sync(phone, desktop);

      desktop.markContextRead(channel, clock - 100, explicit: true);
      await sync(desktop, phone);

      expect(phone.activeChannelOverrides, isEmpty);
    });

    test('a read past the baseline stamps a clear with the advance', () async {
      final phone = await device('phone');
      phone.markContextRead(channel, clock - 100);
      expect(phone.markChannelUnread(channel), isTrue);
      await phone.flush();
      final set = ownGroup(phone)['ov_s:$channel']!;
      clock++;
      phone.markContextRead(channel, clock - 50);
      await phone.flush();
      final group = ownGroup(phone);
      expect(group[channel], clock - 50);
      // A fresh clear, not only the old max(S,C) floor: it defeats a peer's
      // equal-stamp set made concurrently at the newer baseline.
      expect(group['ov_c:$channel'], greaterThan(set));
    });

    test(
      'an own v2 head far ahead raises the next reservation above it',
      () async {
        final phone = await device('phone');
        phone.markContextRead(channel, clock - 100);
        expect(phone.markChannelUnread(channel), isTrue);
        await phone.flush();
        final journal = ReadStateStorage(prefs).readJournal(
          '${keys.public}:${Uri.encodeComponent(normalizeCommunityRelayUrl(phone.relayUrl))}',
        )!;
        final slot = journal['unreadSlot'] as String;
        // A restored or fast-clocked copy of this installation wrote ahead.
        final ahead = clock + 1000;
        final record = NostrEvent(
          id: 'event-ahead',
          pubkey: keys.public,
          createdAt: ahead,
          kind: EventKind.readState,
          tags: [
            ['d', '$readStateUnreadDTagPrefix$slot'],
            ['t', readStateUnreadTag],
          ],
          content: crypto.encrypt(
            jsonEncode(
              ReadStateBlob(
                clientId: journal['clientId'] as String,
                contexts: ownUnread(phone),
                version: 2,
              ).toJson(),
            ),
          ),
          sig: 'sig',
        );
        final signed = signedBy(keys, record);
        relay.retained['$readStateUnreadDTagPrefix$slot'] = signed;
        relay.deliver(signed);
        await pumpEventQueue();
        phone.clearChannelOverride(channel);
        await phone.flush();
        final head = relay.retained['$readStateUnreadDTagPrefix$slot']!;
        expect(head.createdAt, greaterThan(ahead));
        expect(phone.activeChannelOverrides, isEmpty);
      },
    );

    test('a journaled unread retry superseded by a newer own head is rebuilt '
        'above it after restart', () async {
      final phone = await device('phone');
      phone.markContextRead(channel, clock - 100);
      await phone.flush();
      final journalKey =
          '${keys.public}:${Uri.encodeComponent(normalizeCommunityRelayUrl(phone.relayUrl))}';
      relay.failNext = true;
      expect(phone.markChannelUnread(channel), isTrue);
      await phone.flush();
      final journal = ReadStateStorage(prefs).readJournal(journalKey)!;
      expect(journal['unreadPending'] as Map, hasLength(1));
      final coordinate = '$readStateUnreadDTagPrefix${journal['unreadSlot']}';
      phone.dispose(flushPending: false);
      // A newer own head without the mark lands while the packet is journaled.
      final ahead = clock + 100;
      relay.retained[coordinate] = signedBy(
        keys,
        NostrEvent(
          id: '',
          pubkey: keys.public,
          createdAt: ahead,
          kind: EventKind.readState,
          tags: [
            ['d', coordinate],
            ['t', readStateUnreadTag],
          ],
          content: crypto.encrypt(
            jsonEncode(
              ReadStateBlob(
                clientId: journal['clientId'] as String,
                contexts: const {},
                version: 2,
              ).toJson(),
            ),
          ),
          sig: '',
        ),
      );
      final restarted = await device('phone');
      await restarted.flush();
      await restarted.flush();
      expect(relay.retained[coordinate]!.createdAt, greaterThan(ahead));
      final desktop = await device('desktop');
      expect(desktop.activeChannelOverrides, {channel});
    });

    test('an unreadable own unread head refuses only the unread step', () async {
      final phone = await device('phone');
      phone.markContextRead(channel, clock - 100);
      await phone.flush();
      final journalKey =
          '${keys.public}:${Uri.encodeComponent(normalizeCommunityRelayUrl(phone.relayUrl))}';
      final journal = ReadStateStorage(prefs).readJournal(journalKey)!;
      final coordinate = '$readStateUnreadDTagPrefix${journal['unreadSlot']}';
      final unreadable = signedBy(
        keys,
        NostrEvent(
          id: '',
          pubkey: keys.public,
          createdAt: clock,
          kind: EventKind.readState,
          tags: [
            ['d', coordinate],
            ['t', readStateUnreadTag],
          ],
          content: crypto.encrypt('{"v":2}'),
          sig: '',
        ),
      );
      relay.retained[coordinate] = unreadable;
      expect(phone.markChannelUnread(channel), isTrue);
      phone.setThreadFollow(channel, root, true);
      await phone.flush();
      expect(relay.retained[coordinate]!.id, unreadable.id);
      expect(
        decodeThreadFollowsBlob(
          crypto.decrypt(relay.followEvents().single.content),
        )!.choices.keys,
        [threadFollowKey(channel, root)],
      );
      expect(phone.syncError, isA<StateError>());
    });

    test(
      'a snapshot read after dispose is neither decoded nor settled',
      () async {
        final phone = await device('phone');
        phone.markContextRead(channel, clock - 100);
        await phone.flush();
        expect(phone.snapshotRead, isTrue);
        // An own record that doesn't decode: walking it would mark the read
        // incomplete.
        final journalKey =
            '${keys.public}:${Uri.encodeComponent(normalizeCommunityRelayUrl(phone.relayUrl))}';
        final journal = ReadStateStorage(prefs).readJournal(journalKey)!;
        final coordinate = '$readStateUnreadDTagPrefix${journal['unreadSlot']}';
        relay.retained[coordinate] = signedBy(
          keys,
          NostrEvent(
            id: '',
            pubkey: keys.public,
            createdAt: clock,
            kind: EventKind.readState,
            tags: [
              ['d', coordinate],
              ['t', readStateUnreadTag],
            ],
            content: crypto.encrypt('{"v":2}'),
            sig: '',
          ),
        );
        phone.markContextRead(channel, clock - 50);
        final gate = Completer<void>();
        relay.hold = gate.future;
        final fetches = relay.fetches;
        final publish = phone.flush().catchError((Object _) {});
        await pumpEventQueue();
        expect(relay.fetches, fetches + 1);

        phone.dispose(flushPending: false);
        gate.complete();
        await publish;

        expect(phone.snapshotRead, isTrue);
      },
    );

    test('a journaled unread retry superseded by a newer own head and left '
        'out of an overfull fallback stays pending and fails visibly, without '
        'holding back the rest of the flush', () async {
      final phone = await device('phone');
      phone.markContextRead(channel, clock - 100);
      await phone.flush();
      final journalKey =
          '${keys.public}:${Uri.encodeComponent(normalizeCommunityRelayUrl(phone.relayUrl))}';
      relay.failNext = true;
      expect(phone.markChannelUnread(channel), isTrue);
      await phone.flush();
      final journal = ReadStateStorage(prefs).readJournal(journalKey)!;
      expect(journal['unreadPending'] as Map, hasLength(1));
      final coordinate = '$readStateUnreadDTagPrefix${journal['unreadSlot']}';
      phone.dispose(flushPending: false);
      // A newer own head without the mark lands while the packet is journaled.
      final ahead = clock + 100;
      relay.retained[coordinate] = signedBy(
        keys,
        NostrEvent(
          id: '',
          pubkey: keys.public,
          createdAt: ahead,
          kind: EventKind.readState,
          tags: [
            ['d', coordinate],
            ['t', readStateUnreadTag],
          ],
          content: crypto.encrypt(
            jsonEncode(
              ReadStateBlob(
                clientId: journal['clientId'] as String,
                contexts: const {},
                version: 2,
              ).toJson(),
            ),
          ),
          sig: '',
        ),
      );
      await overfill();
      final restarted = await device('phone');
      // A fresh read and a follow queued beside the held packet still go out.
      restarted.markContextRead('chan-2', clock - 50);
      final follow = restarted.setThreadFollow(channel, root, true);
      await restarted.flush();
      await follow;
      // The first pass already published the rest beside the held packet.
      expect(
        readStateBlobs().any((blob) => blob['chan-2'] == clock - 50),
        isTrue,
      );
      final desktop = await device('desktop');
      expect(
        desktop.threadFollows[threadFollowKey(channel, root)]?.follow,
        isTrue,
      );
      await restarted.flush();
      expect(relay.retained[coordinate]!.createdAt, ahead);
      expect(
        ReadStateStorage(prefs).readJournal(journalKey)!['unreadPending']
            as Map,
        hasLength(1),
      );
      expect(
        restarted.syncError,
        isA<StateError>().having(
          (e) => e.message,
          'message',
          readStateFullMessage,
        ),
      );
      expect(restarted.activeChannelOverrides, contains(channel));
    });

    test('an unread write superseded by a newer own head is rebuilt above it, '
        'not acknowledged', () async {
      final phone = await device('phone');
      phone.markContextRead(channel, clock - 100);
      await phone.flush();
      final journal = ReadStateStorage(prefs).readJournal(
        '${keys.public}:${Uri.encodeComponent(normalizeCommunityRelayUrl(phone.relayUrl))}',
      )!;
      final coordinate = '$readStateUnreadDTagPrefix${journal['unreadSlot']}';
      // A restored copy of this installation already holds a newer head that
      // lacks the mark, so the relay keeps it and the write is a no-op.
      final ahead = clock + 1000;
      relay.beforePublish = (event) {
        if (event.tags.first[1] != coordinate) return;
        relay.beforePublish = null;
        final head = signedBy(
          keys,
          NostrEvent(
            id: '',
            pubkey: keys.public,
            createdAt: ahead,
            kind: EventKind.readState,
            tags: event.tags,
            content: crypto.encrypt(
              jsonEncode(
                ReadStateBlob(
                  clientId: journal['clientId'] as String,
                  contexts: const {},
                  version: 2,
                ).toJson(),
              ),
            ),
            sig: '',
          ),
        );
        relay.retained[coordinate] = head;
        relay.deliver(head);
      };
      expect(phone.markChannelUnread(channel), isTrue);
      await phone.flush();
      await phone.flush();

      final head = relay.retained[coordinate]!;
      expect(head.createdAt, greaterThan(ahead));
      final desktop = await device('desktop');
      expect(desktop.activeChannelOverrides, {channel});
    });

    test('a follow that overflows the snapshot is refused, and reads still '
        'publish', () async {
      final phone = await device('phone');
      phone.markContextRead(channel, clock - 100);
      await phone.flush();
      // Fill the shared snapshot to its event ceiling with unrelated records.
      final free = readStateSnapshotMaxEvents - relay.retained.length;
      for (var i = 0; i < free; i++) {
        relay.retained['other-$i'] = NostrEvent(
          id: 'other-$i',
          pubkey: keys.public,
          createdAt: clock - 1000,
          kind: EventKind.readState,
          tags: [
            ['d', 'other-$i'],
          ],
          content: '',
          sig: 'sig',
        );
      }
      phone.markContextRead(channel, clock - 50);
      await phone.flush();
      expect(phone.syncError, isNull);

      expect(await phone.setThreadFollow(channel, 'a' * 64, true), isFalse);
      expect(
        (phone.syncError as StateError?)?.message,
        threadFollowsFullMessage,
      );
      expect(phone.threadFollows, isEmpty);
      phone.markContextRead(channel, clock - 10);
      await phone.flush();
      expect(phone.syncError, isNull);
      expect(relay.followEvents(), isEmpty);
    });

    test('a follow is refused at startup when the snapshot is already full, '
        'before any publication', () async {
      for (var i = 0; i < readStateSnapshotMaxEvents; i++) {
        relay.retained['other-$i'] = NostrEvent(
          id: 'other-$i',
          pubkey: keys.public,
          createdAt: clock - 1000,
          kind: EventKind.readState,
          tags: [
            ['d', 'other-$i'],
          ],
          content: '',
          sig: 'sig',
        );
      }
      final phone = await device('phone');

      expect(await phone.setThreadFollow(channel, 'a' * 64, true), isFalse);
      expect(
        (phone.syncError as StateError?)?.message,
        threadFollowsFullMessage,
      );
      expect(phone.threadFollows, isEmpty);
      expect(relay.followEvents(), isEmpty);
    });

    test('a peer read that never saw the mark unread deactivates it', () async {
      final phone = await device('phone');
      final desktop = await device('desktop');
      phone.markContextRead(channel, clock - 100);
      expect(phone.markChannelUnread(channel), isTrue);

      // The desktop, not yet merged, catches up past the baseline.
      desktop.markContextRead(channel, clock - 50);
      await sync(desktop, phone);
      await sync(phone, desktop);

      // Accepted limitation: the unread is lost and nothing restores it.
      expect(phone.activeChannelOverrides, isEmpty);
      expect(desktop.activeChannelOverrides, isEmpty);
    });

    test('a stray message or thread group from a peer is ignored and not '
        'carried', () async {
      final phone = await device('phone');
      final message = msgContextKey('b' * 64);
      final thread = threadContextKey(root);
      relay.retained['read-state-unread-v2:peer'] = _readStateEvent(
        unread: true,
        keys: keys,
        crypto: crypto,
        clientId: 'peer',
        slot: 'peer',
        contexts: {
          message: 10,
          'ov_s:$message': clock - 20,
          'ov_c:$message': 0,
          'ov_b:$message': 10,
          thread: 10,
          'ov_s:$thread': clock - 20,
          'ov_c:$thread': 0,
          'ov_b:$thread': 10,
        },
        createdAt: clock - 10,
      );
      await reconnect(phone);
      phone.markContextRead(channel, clock - 5);
      await phone.flush();

      expect(phone.activeChannelOverrides, isEmpty);
      final own = relay.retained.entries
          .where(
            (e) =>
                e.key != 'read-state-unread-v2:peer' &&
                hasValidReadStateTags(e.value),
          )
          .map((e) => decodeReadStateBlob(crypto.decrypt(e.value.content))!)
          .single
          .contexts;
      expect(own.keys.where((key) => key.startsWith('ov_')), isEmpty);
    });

    test('an Inbox mark unread goes stale once a peer reads past it', () async {
      final phone = await device('phone');
      final desktop = await device('desktop');
      final row = buildInboxItems([
        FeedItem(
          id: 'b' * 64,
          kind: 9,
          pubkey: 'alice',
          content: 'hi',
          createdAt: clock - 100,
          channelId: channel,
          channelName: '',
          tags: const [],
          category: 'mention',
        ),
      ]).single;
      phone.markContextRead(channel, clock - 100);
      int? marker(String context) => phone.getEffectiveTimestamp(context);
      // Marked unread on the phone, at the frontier the row was read at.
      final overrides = {row.id: inboxItemReadAt(row, markerOf: marker)};
      bool done() => isInboxItemDone(
        row,
        markerOf: marker,
        localUnreadOverrides: overrides,
        localDoneSet: const {},
      );
      expect(done(), isFalse);

      desktop.markContextRead(channel, clock - 10, explicit: true);
      await sync(desktop, phone);

      expect(done(), isTrue);
    });

    test('a first explicit message read publishes only its frontier', () async {
      final phone = await device('phone');
      final message = msgContextKey('c' * 64);
      phone.markContextRead(message, clock - 20, explicit: true);
      // Passive reading of another message stays on this device.
      phone.markContextRead(msgContextKey('d' * 64), clock - 20);
      await phone.flush();

      final published = readStateBlobs().single;
      expect(published, {message: clock - 20});
    });

    test(
      'channel mark unread fails visibly when the primary is full',
      () async {
        final phone = await device('phone');
        var failed = false;
        for (var index = 0; index < 1000 && !failed; index++) {
          failed = !phone.markChannelUnread(index.toString().padLeft(36, '0'));
        }
        expect(failed, isTrue);
        // Ordinary reading still works at the ceiling.
        phone.markContextRead(channel, clock - 1);
        expect(phone.getEffectiveTimestamp(channel), clock - 1);
      },
    );
  }
}

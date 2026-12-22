# Relay unreads on mobile

Proposed final rollout step for iOS and Android. A read on desktop should clear
the same item on the phone, even when the phone missed the message. Reading on
the phone must still work offline. See the [mobile vision](../VISION_MOBILE.md)
and [activity contract](https://github.com/block/buzz/blob/main/docs/buzz-v1-activity.md).

## When to switch

Keep `BUZZ_V1_ACTIVITY` off by default. The first enabled release carries
existing unreads and sends marks while retaining local display. Only ship
the display change in a later release, after desktop has switched. Enabling
sync alone in the earlier build must never change what people see.

Choose one source for all surfaces per community origin and signed-in key.
Keep local display through carryover and until a complete post-carryover
activity list is available. Publish the switch together with that snapshot.
Persist enough information to distinguish a returning relay reader with a
discarded cache from a first transfer. Never repeat carryover to rebuild a cache.

## What people see

Use shared selectors over the [activity store](../lib/shared/relay/buzz_v1/activity_store.dart)
with pending actions applied in order. Keep verified local messages for text,
authors and navigation. A missing preview must not hide an unread target.

| Surface | Rule |
| --- | --- |
| Messages, DMs and Solo | Use the matching conversation's unread flag. Show attention for an unread participating or followed thread under its parent without advancing the parent's read position. A broadcast can affect both rows. |
| Unreads filter and Next Unread | Use the same visible attention as the list, visiting a parent once even with several unread threads. Preserve ordering and expose the threads that explain the highlight. |
| Activity and its bell | Match DMs and Solo by conversation and threads by root. Group once by the existing inbox key, including relay-only targets. Keep local Done, reminders and drafts. The bell follows the remaining unread groups. |
| Mentions | Match by event ID. A mention can still get through a mute. Fetch the separate mentions feed on open and page on demand, following even empty pages with a cursor. |
| Badges | Keep each badge's unit. Use whole-list totals for counts by kind (mentions cap at 99). Count eligible Summary groups once for the app icon. Never add overlapping mention, thread and conversation totals. Exclude archived channels and hidden DMs from badges. |

Use the relay's unread mention IDs for updates. An omitted ID means read
only strictly after the supplied cutoff. Keep older evidence and refresh
an open feed after reset. Until an exact count is available, show a dot for
known attention where supported and withhold the number. Never turn missing
information into zero. The current list parser needs mention coverage and
read positions before it can support this display.

## Reading and recovery

- Apply a queued mark immediately and retain it outside the disposable cache.
  Send it after carryover. Retry an uncertain write with the original operands
  before later marks in that scope. A message unread rewinds from that message
  in its timeline or thread. Respect the account floor and any earlier unread.
  Use the relay's returned position and optional `unread_from` for navigation.
- Reconcile applied marks with returned rows or a subsequent refresh if rows
  were omitted. Keep newer pending actions visible. Surface rejected actions
  and restore confirmed state. A read on another device can clear a manual
  unread. Never revive it from an old local flag.
- Cold launch shows the last complete scoped snapshot and pending actions
  immediately. Refresh with the existing sync loop. A signal triggers a delta
  read. No screen starts its own list subscription. Stage replacement pages
  privately, catch up from the initial marker and publish together. On removal,
  drop dependent threads and mentions. Ignore late results after a switch.
- Offline or on transient failure, keep the last good view with stale status
  and retry. Without a usable snapshot after cutover, keep conversations
  accessible and show loading or an error with retry, never an all-read screen.
- A relay that never offered version 2 keeps the existing local experience.
  Confirmed loss of support after cutover makes relay counts unavailable.
  Retain queued marks for recovery. Discovery failure alone is transient.
- To roll back, ship with the switch off. Stop activity requests and use the
  existing local read path everywhere. Keep saving local actions throughout
  rollout. Remote-only changes may differ on rollback because the two stores
  do not synchronize. Preserve pending writes for ordered recovery on re-enable.

## Acceptance journey

Carry an unread DM, then read it on desktop while the phone is offline.
Reopen the phone, mark a thread reply unread and restart offline. Reconnect
and verify the DM clears, the thread remains reachable once, and reading it
on desktop clears the phone's indicators. Repeat with a muted mention and
a broadcast. Interrupt paging, switch identities, remove and restore support,
then roll back. Check for false clears, duplicate counts and cross-account rows.

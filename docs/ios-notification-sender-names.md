# Sender names in iOS notifications

A notification for a resolved message shows the sender's readable name when
available. The iOS communication intent keeps its stable sender identifier
as `INPerson.customIdentifier`, but never exposes it as a person handle. If
the sender has no usable name, omit the sender label. This does not change
the [message body](adr/0002-notification-message-text.md),
[Reply](adr/0004-notification-reply.md), or preview settings.

The extension uses the sender's ordinary profile (kind 0) for the name and
avatar. For a message resolved with a federated identity assertion, it can
also use the verified display name for the exact sender key. It checks the
configured HTTPS relay's NIP-11 profile capability without credentials or
redirects, then reuses that message's assertion to query the advertised
signer's current kind 30382 record. An inactive, invalid, undiscoverable, or
late record cannot override the ordinary profile. A verified name changes
only the label, not the avatar, the sender key, or authorization.

At most one discovery read and one profile query run per eligible resolved
push; both share the existing 1.5-second enrichment window. A push otherwise
ready with a fresh cached ordinary name does not wait on the verified lookup,
and one that needs no other enrichment skips it. Non-federated communities
trigger neither read. The extension does not persist
verified names or the advertised signing key; the next eligible push checks
again instead of reusing a result after a relay or account change.

# Changelog

The package version is the extension API's contract. Until 1.0 it is a
preview: a minor version (0.1 to 0.2) may break extensions, and a patch
version won't. Each entry says what changed in meaning, not just in shape.
The compiler catches renames and removals; read the entry for the rest.

## 0.1.1

- `ExtensionDestination.visibleByDefault`, `true` unless set, says whether
  a destination's navigation entry shows before the user chooses. Settings
  lists every destination with a switch to show or hide it on that device,
  and hiding an open destination closes its page. Existing destinations are
  unchanged.

## 0.1.0

First preview.

- `BuzzExtension` contributes top-level `ExtensionDestination`s.
- `ExtensionHost` gives the active identity, identity changes, relay
  subscriptions (one REQ for up to `maxExtensionFilters` filters, deduplicated
  and resumed across reconnects, ending when the identity changes), publishing
  signed by the active identity, and lent `ExtensionWidgets`.
- `ExtensionWidgets.markdown` renders plain Markdown, without chat semantics.
- `package:buzz_extension_api/testing.dart` provides `FakeExtensionHost` and
  `FakeExtensionWidgets` for extensions' own tests. Like the app, the fake
  host ends every subscription when the identity changes and drops what a
  paused listener hadn't taken, even from a subscription that had already
  ended.

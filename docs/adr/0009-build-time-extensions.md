# Build-time extensions

A distributor's build can add its own top-level destinations to the mobile app through [build-time extensions](../../CONTEXT.md#build-time-extension), without forking the app. An extension is an ordinary Dart package that implements `BuzzExtension` from `packages/buzz_extension_api`. The app's extension registry, `lib/extensions.dart`, returns the list of extensions compiled into the build; in this repository it is empty. To include extensions, a distributor's release tooling replaces that one file before building and adds the extension packages to the app's dependencies. Nothing is downloaded or loaded at runtime.

Each extension lists destinations, and each destination becomes a navigation entry after Home and Messages that opens the extension's page under the app's header. The app gives the extension an `ExtensionHost`: the active identity's public key and relay, relay subscriptions and publishing, and the app's Markdown, avatar and display-name widgets. The host signs what an extension publishes, so an extension never holds a key, and it reads and writes only through the active community's relay session. A build with no extensions looks and behaves exactly as it does without this mechanism.

We chose this so that functionality one distributor needs can ship in that distributor's build without this repository knowing about it, the same reasoning that keeps organization values out of the code in [ADR 0001](0001-internal-and-public-mobile-builds.md). iOS forbids running code that wasn't in the reviewed binary, and Flutter compiles release builds ahead of time, so the extension point has to be resolved when the app is built.

## Considered options

- **A fork per distributor.** Rejected because every fork pays the cost of merging every change to the app, and changes to the fork can't be reviewed here.
- **Runtime plugins (downloaded code or web views).** Rejected: app stores forbid downloaded executable code, and a web view would need its own sign-in and key handling, which the host facade avoids.
- **A compile-time setting that names extensions.** Rejected because a `--dart-define` can't add imports. Replacing a single, otherwise empty file is the smallest seam that can.
- **Giving extensions the app's providers.** Rejected because every internal change would then risk breaking a distributor's build. The narrow, versioned API (`buzzExtensionApiVersion`) is the only surface an extension can depend on.

## Consequences

The API in `packages/buzz_extension_api` is a contract with code outside this repository. Members may be added with defaults; renaming or removing one, or changing what one means, increases `buzzExtensionApiVersion`.

Extensions run with the app's privileges: they can publish any event as the active identity. Whoever builds with an extension is responsible for reviewing it, as for any other dependency.

A subscription belongs to the identity it started under and ends when the active identity changes, so an extension must subscribe again after `identityChanges` emits. Reconnects and session rebuilds for the same identity are handled by the host. A subscription signals once, through `onStoredEventsDelivered`, when every filter's stored events have arrived, so an extension can tell an empty result from one still loading without guessing with a timer.

Relay refusals reach extensions as the API's own types, `ExtensionSubscriptionClosed` and `ExtensionPublishRejected`, so an extension can handle them without depending on the app's relay code. Having no active identity is a `StateError`.

Extension destinations appear as additional buttons beside the native iOS Home and Messages tabs rather than inside them, because those tabs are a native control that knows only its two items. Each entry carries the accessibility identifier `extension-destination-<extension id>-<destination id>` for UI automation.

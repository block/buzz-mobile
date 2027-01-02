part of '../search_page.dart';

class _NativeFieldController {
  MethodChannel? channel;
  bool pendingFocus = false;

  void focus([String? query]) {
    pendingFocus = channel == null;
    unawaited(channel?.invokeMethod<void>('focus', query));
  }

  void dismiss() {
    pendingFocus = false;
    unawaited(channel?.invokeMethod<void>('dismiss'));
  }
}

class _NativeField extends HookWidget {
  const _NativeField({
    required this.controller,
    required this.initialText,
    required this.onChanged,
    required this.onSubmitted,
  });

  final _NativeFieldController controller;
  final String initialText;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    useEffect(() {
      unawaited(controller.channel?.invokeMethod<void>('theme', dark));
      return null;
    }, [dark]);
    useEffect(
      () => () {
        controller.channel?.setMethodCallHandler(null);
        controller.channel = null;
      },
      [controller],
    );

    // UIKit owns edits, including marked text and keyboard dictation. Only
    // send text back when the user explicitly chooses a recent query.
    return UiKitView(
      key: const Key('search-field'),
      viewType: 'buzz/search',
      creationParams: {'text': initialText, 'dark': dark},
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: (id) {
        if (!context.mounted) return;
        final channel = MethodChannel('buzz/search/$id');
        controller.channel = channel;
        channel.setMethodCallHandler((call) async {
          if (!context.mounted) return;
          switch (call.method) {
            case 'changed':
              onChanged(call.arguments as String);
            case 'submitted':
              onSubmitted(call.arguments as String);
          }
        });
        if (controller.pendingFocus) controller.focus(initialText);
      },
    );
  }
}

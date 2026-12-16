import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

/// Uses the installed iOS version's switch, with Flutter handling input.
class BuzzSwitch extends HookWidget {
  const BuzzSwitch({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isIOS) {
      return Switch.adaptive(value: value, onChanged: onChanged);
    }
    final channel = useState<MethodChannel?>(null);
    final enabled = onChanged != null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final options = {'value': value, 'enabled': enabled, 'dark': dark};
    final current = channel.value;
    useEffect(() {
      current?.invokeMethod<void>('update', options);
      return null;
    }, [current, value, enabled, dark]);

    return SizedBox(
      width: 64,
      height: 44,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeSemantics(
            child: UiKitView(
              viewType: 'buzz/switch',
              creationParams: options,
              creationParamsCodec: const StandardMessageCodec(),
              onPlatformViewCreated: (id) {
                if (context.mounted) {
                  channel.value = MethodChannel('buzz/switch/$id');
                }
              },
            ),
          ),
          // Keep the existing adaptive switch's gestures, keyboard handling
          // and merged row semantics. UIKit supplies only the visible control.
          Opacity(
            opacity: 0,
            alwaysIncludeSemantics: true,
            child: Switch.adaptive(value: value, onChanged: onChanged),
          ),
        ],
      ),
    );
  }
}

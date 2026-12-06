import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

/// Removes the native layer while hidden so a returning route starts on its poster.
class IosAvatarVideo extends HookWidget {
  const IosAvatarVideo({
    super.key,
    required this.url,
    required this.playing,
    required this.poster,
  });

  final Uri url;
  final bool playing;
  final Widget poster;

  @override
  Widget build(BuildContext context) {
    final channel = useState<MethodChannel?>(null);
    final state = useState('loading');
    useEffect(() {
      final current = channel.value;
      if (current == null || !playing) return null;
      var active = true;
      var receivedEvent = false;
      current.setMethodCallHandler((call) async {
        if (active && call.method == 'state') {
          receivedEvent = true;
          state.value = call.arguments as String;
        }
      });
      Future<void> readState() async {
        try {
          final initial = await current.invokeMethod<String>('state');
          if (active && !receivedEvent) state.value = initial ?? 'loading';
        } on PlatformException {
          if (active) state.value = 'failed';
        } on MissingPluginException {
          if (active) state.value = 'failed';
        }
      }

      readState();
      return () {
        active = false;
        current.setMethodCallHandler(null);
      };
    }, [channel.value, playing]);
    useEffect(() {
      if (!playing) {
        channel.value = null;
        state.value = 'loading';
      }
      return null;
    }, [playing]);
    final ready = playing && state.value == 'ready';
    return Stack(
      fit: StackFit.expand,
      children: [
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: ready ? 0 : 1,
            duration: ready ? const Duration(milliseconds: 160) : Duration.zero,
            child: poster,
          ),
        ),
        if (playing && state.value != 'failed')
          IgnorePointer(
            child: Opacity(
              opacity: ready ? 1 : 0,
              child: UiKitView(
                viewType: 'buzz/avatar-video',
                creationParams: {'url': url.toString()},
                creationParamsCodec: const StandardMessageCodec(),
                onPlatformViewCreated: (id) {
                  if (context.mounted) {
                    channel.value = MethodChannel('buzz/avatar-video/$id');
                  }
                },
              ),
            ),
          ),
      ],
    );
  }
}

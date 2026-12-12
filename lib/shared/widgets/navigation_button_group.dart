import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show PlatformViewHitTestBehavior;
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';

import '../theme/theme.dart';
import 'buzz_navigation_metrics.dart';
import 'ios_glass_navigation_button.dart';
import 'native_route_controls.dart';

/// One icon control's content, for drawing it inside a
/// [NavigationButtonGroup].
@immutable
class NavigationGroupItem {
  const NavigationGroupItem({
    required this.icon,
    required this.materialIcon,
    required this.semanticLabel,
    required this.onPressed,
    this.overlay,
  });

  /// The native glyph on iOS.
  final IosGlassNavigationIcon icon;

  /// The glyph on Android.
  final IconData materialIcon;
  final String semanticLabel;
  final VoidCallback? onPressed;

  /// Drawn over the glyph without taking taps, such as an unread dot.
  final Widget? overlay;
}

/// A header control that joins the controls beside it in one pill.
///
/// [joinNavigationButtons] joins runs of these. A control stays on its own,
/// as a circle, by not implementing this: the community avatar, Back and
/// Close, text buttons, and filled primary buttons.
abstract interface class NavigationGroupable implements Widget {
  NavigationGroupItem get groupItem;
}

/// Joins each run of two or more [NavigationGroupable] header controls into
/// one [NavigationButtonGroup], dropping the spacers between them. Anything
/// else breaks a run and is kept as it is.
List<Widget> joinNavigationButtons(List<Widget> actions) {
  final joined = <Widget>[];
  final run = <NavigationGroupable>[];
  final spacers = <Widget>[];
  void flush() {
    if (run.length > 1) {
      joined.add(
        NavigationButtonGroup(items: [for (final c in run) c.groupItem]),
      );
    } else {
      joined.addAll(run);
    }
    run.clear();
  }

  for (final action in actions) {
    if (action is NavigationGroupable) {
      if (run.isEmpty) joined.addAll(spacers);
      spacers.clear();
      run.add(action);
    } else if (run.isNotEmpty && _isSpacer(action)) {
      // Held until the next control shows whether it's inside a run.
      spacers.add(action);
    } else {
      flush();
      joined
        ..addAll(spacers)
        ..add(action);
      spacers.clear();
    }
  }
  flush();
  joined.addAll(spacers);
  return joined;
}

bool _isSpacer(Widget widget) =>
    widget is SizedBox && widget.child == null && widget.height == null;

/// Header icon controls side by side in one pill, the height of a single
/// round control, with each icon its own full-size button.
///
/// On iOS it's the native bar's glass capsule, hosted as one platform view.
/// On Android it's the round control's fill and stroke stretched to a pill,
/// and a pressed icon highlights only its own circle.
class NavigationButtonGroup extends HookWidget {
  const NavigationButtonGroup({required this.items, this.gap = 0, super.key});

  static const viewType = 'buzz/navigation_glass_group';

  final List<NavigationGroupItem> items;

  /// Extra room between neighbouring icons on Android, split between their
  /// tap targets.
  final double gap;

  @override
  Widget build(BuildContext context) =>
      defaultTargetPlatform == TargetPlatform.iOS
      ? _buildIos(context)
      : _buildAndroid(context);

  Widget _buildAndroid(BuildContext context) {
    const size = androidNavigationActionSize;
    final style = androidNavigationButtonStyle(context).copyWith(
      backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
      side: const WidgetStatePropertyAll(BorderSide.none),
    );
    final last = items.length - 1;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: context.buzz.surfaceApp,
        shape: StadiumBorder(side: context.navigationControlStroke),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, item) in items.indexed)
            _AndroidCell(
              item: item,
              style: style,
              // Half the gap on each side that faces a neighbour.
              padding: EdgeInsetsDirectional.only(
                start: index == 0 ? 0 : gap / 2,
                end: index == last ? 0 : gap / 2,
              ),
              size: size,
            ),
        ],
      ),
    );
  }

  Widget _buildIos(BuildContext context) {
    const size = buzzNavigationActionSize;
    final width = size * items.length;
    final visible = useNativeRouteControlsVisible(context);
    final nativeChannel = useState<MethodChannel?>(null);
    final itemsRef = useRef(items)..value = items;
    final brightness = context.theme.brightness.name;
    final foreground = context.colors.onSurface.toARGB32();
    final enabled = [for (final item in items) item.onPressed != null];

    useEffect(() {
      final channel = nativeChannel.value;
      if (channel == null) return null;
      channel.setMethodCallHandler((call) async {
        if (call.method == 'pressed' && call.arguments is int) {
          final index = call.arguments as int;
          if (index < itemsRef.value.length) {
            itemsRef.value[index].onPressed?.call();
          }
        }
      });
      return () => channel.setMethodCallHandler(null);
    }, [nativeChannel.value]);

    final appearance = <String, Object>{
      'brightness': brightness,
      'foregroundColor': foreground,
      'enabled': enabled,
    };
    useEffect(() {
      final channel = nativeChannel.value;
      if (channel != null) {
        unawaited(channel.invokeMethod<void>('setAppearance', appearance));
      }
      return null;
    }, [nativeChannel.value, brightness, foreground, ...enabled]);

    // Native glass can't sit under a covering route, so hold its place.
    if (!visible) return SizedBox(width: width, height: size);
    final content = [
      for (final item in items)
        {'icon': item.icon.name, 'label': item.semanticLabel},
    ];
    return SizedBox(
      width: width,
      height: size,
      child: Stack(
        children: [
          // Each cell keeps its name and place on the Flutter side, as a lone
          // control does. The native view above takes every touch.
          Row(
            children: [
              for (final item in items)
                Tooltip(
                  message: item.semanticLabel,
                  excludeFromSemantics: true,
                  child: const SizedBox.square(dimension: size),
                ),
            ],
          ),
          Positioned.fill(
            child: UiKitView(
              // A new set of icons needs a new native view.
              key: ValueKey(content.map((c) => c['icon']).join(',')),
              viewType: viewType,
              hitTestBehavior: PlatformViewHitTestBehavior.opaque,
              creationParams: <String, Object>{
                'items': content,
                'controlSize': size,
                'iconSize': buzzNavigationIconSize,
                ...appearance,
              },
              creationParamsCodec: const StandardMessageCodec(),
              onPlatformViewCreated: (viewId) {
                nativeChannel.value = MethodChannel('$viewType/$viewId');
              },
            ),
          ),
          for (final (index, item) in items.indexed)
            if (item.overlay case final overlay?)
              Positioned(
                left: index * size,
                top: 0,
                width: size,
                height: size,
                child: IgnorePointer(child: overlay),
              ),
        ],
      ),
    );
  }
}

class _AndroidCell extends StatelessWidget {
  const _AndroidCell({
    required this.item,
    required this.style,
    required this.padding,
    required this.size,
  });

  final NavigationGroupItem item;
  final ButtonStyle style;
  final EdgeInsetsDirectional padding;
  final double size;

  @override
  Widget build(BuildContext context) {
    final overlay = item.overlay;
    final button = Stack(
      alignment: Alignment.center,
      children: [
        IconButton(
          tooltip: item.semanticLabel,
          style: style,
          icon: Icon(item.materialIcon),
          onPressed: item.onPressed,
        ),
        if (overlay != null)
          Positioned.fill(child: IgnorePointer(child: overlay)),
      ],
    );
    if (padding == EdgeInsetsDirectional.zero) return button;
    // The room beside the icon still presses it.
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: item.onPressed,
      child: Padding(padding: padding, child: button),
    );
  }
}

import 'package:flutter/foundation.dart';

/// Local exploration switch: Buzz draws its own chrome (headers, tab bar,
/// round buttons, chips, menus and sheets) in Flutter with the desktop design
/// system's tokens on every platform, instead of native iOS glass and
/// Material defaults. Behavior such as haptics, back gestures and keyboard
/// handling still follows the device.
const bool useBuzzChrome = true;

/// The platform whose chrome to draw. With [useBuzzChrome] on, every device
/// takes the Flutter path, so one look runs everywhere.
TargetPlatform get chromePlatform =>
    useBuzzChrome ? TargetPlatform.android : defaultTargetPlatform;

/// Whether chrome uses native iOS controls.
bool get usesNativeChrome => chromePlatform == TargetPlatform.iOS;

/// Glass trial: floating chrome (the tab bar and round floating buttons) uses
/// the `glass` package's liquid glass instead of the frosted blur. Settings
/// flips it so both looks can be compared on a device.
final ValueNotifier<bool> liquidGlassTrial = ValueNotifier(true);

import 'package:flutter/foundation.dart';

/// The platform whose chrome to draw. iPhone keeps native iOS chrome: the
/// UIKit tab bar, glass buttons, menus, alerts and sheets. Android draws
/// Buzz's own chrome in Flutter with the desktop design system's tokens,
/// including the frosted floating tab bar, rather than Material defaults.
TargetPlatform get chromePlatform => defaultTargetPlatform;

/// Whether chrome uses native iOS controls.
bool get usesNativeChrome => chromePlatform == TargetPlatform.iOS;

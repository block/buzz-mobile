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
/// liquid_glass_widgets' glass instead of the frosted blur. Settings
/// flips it so both looks can be compared on a device.
final ValueNotifier<bool> liquidGlassTrial = ValueNotifier(true);

/// Whether floating chrome draws the liquid glass trial. Glass is an iOS
/// accent only: Android keeps its solid floating chrome whatever the switch
/// says, because [chromePlatform] reports Android on every device.
bool get usesLiquidGlass =>
    liquidGlassTrial.value && defaultTargetPlatform == TargetPlatform.iOS;

/// Whether floating chrome (the tab bar pill and the New button) takes the
/// Android look: Buzz's still, light frost with no refraction, a quiet
/// neutral selection and a springy press.
bool get usesSolidFloatingChrome =>
    defaultTargetPlatform == TargetPlatform.android;

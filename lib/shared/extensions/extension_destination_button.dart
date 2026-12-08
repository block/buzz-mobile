import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/navigation_button_surface.dart';
import 'extension_destination_page.dart';
import 'extension_registry.dart';

/// A top-level navigation entry for one extension destination, shown beside
/// the app's own tabs. It opens the destination over the current page.
class ExtensionDestinationButton extends StatelessWidget {
  const ExtensionDestinationButton({
    required this.destination,
    this.size = 56,
    this.canOpen,
    super.key,
  });

  final HostedExtensionDestination destination;

  /// Diameter, matching the navigation it sits beside.
  final double size;

  /// Checked on each tap; when it returns false the tap does nothing, for
  /// example while the page underneath holds work that covering it would
  /// discard.
  final bool Function()? canOpen;

  @override
  Widget build(BuildContext context) {
    void open() {
      if (!(canOpen?.call() ?? true)) return;
      unawaited(HapticFeedback.selectionClick());
      unawaited(openExtensionDestination(context, destination));
    }

    return Semantics(
      identifier: destination.semanticsIdentifier,
      label: destination.destination.label,
      button: true,
      onTap: open,
      child: NavigationButtonSurface(
        capsule: true,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            excludeFromSemantics: true,
            customBorder: const CircleBorder(),
            onTap: open,
            child: SizedBox.square(
              dimension: size,
              child: Icon(destination.destination.icon, size: 24),
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens [destination]'s page.
Future<void> openExtensionDestination(
  BuildContext context,
  HostedExtensionDestination destination,
) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => ExtensionDestinationPage(destination: destination),
  ),
);

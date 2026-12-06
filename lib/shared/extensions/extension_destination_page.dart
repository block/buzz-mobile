import 'package:flutter/material.dart';

import '../widgets/frosted_app_bar.dart';
import '../widgets/frosted_scaffold.dart';
import 'extension_registry.dart';

/// The page an extension destination opens: the app's header and back
/// navigation around the extension's own content.
class ExtensionDestinationPage extends StatelessWidget {
  const ExtensionDestinationPage({required this.destination, super.key});

  final HostedExtensionDestination destination;

  @override
  Widget build(BuildContext context) {
    final label = destination.destination.label;
    return FrostedScaffold(
      appBar: FrostedAppBar(nativeTitle: label, title: Text(label)),
      body: Padding(
        padding: EdgeInsets.only(top: frostedAppBarHeight(context)),
        child: Builder(builder: destination.destination.builder),
      ),
    );
  }
}

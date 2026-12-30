import 'package:flutter/material.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../../../shared/theme/theme.dart';
import '../../../shared/theme/buzz_icons.dart';
import '../../../shared/widgets/reduce_motion.dart';
import '../../../shared/widgets/app_list.dart';
import 'grouping.dart';
import 'preference.dart';

String _name(MinimizedMode mode) => switch (mode) {
  MinimizedMode.gutter => 'Gutter marks',
  MinimizedMode.rows => 'Compact rows',
};

AppListRow minimizedSetting(
  BuildContext context,
  WidgetRef ref,
  Conversation conversation,
) {
  final mode = ref.watch(minimizedModeProvider(conversation));
  return AppListRow(
    title: 'Minimized messages',
    value: _name(mode),
    icon: BuzzIcons.messageSquareText,
    onTap: () => chooseMinimizedMode(context, ref, conversation),
  );
}

Future<bool> chooseMinimizedMode(
  BuildContext context,
  WidgetRef ref,
  Conversation conversation,
) async {
  final provider = minimizedModeProvider(conversation);
  final selected = ref.read(provider);
  final choice = await showModalBottomSheet<MinimizedMode>(
    context: context,
    useSafeArea: true,
    sheetAnimationStyle: reduceMotionOf(context)
        ? AnimationStyle.noAnimation
        : null,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          Padding(
            padding: const EdgeInsets.all(Grid.gutter),
            child: Semantics(
              headingLevel: 2,
              child: Text(
                'Minimized messages',
                style: context.textTheme.titleMedium,
              ),
            ),
          ),
          for (final mode in MinimizedMode.values)
            ListTile(
              selected: mode == selected,
              title: Text(_name(mode)),
              subtitle: Text(
                mode == MinimizedMode.gutter
                    ? 'One line per group'
                    : 'One line per message',
              ),
              trailing: mode == selected ? const Icon(BuzzIcons.check) : null,
              onTap: () => Navigator.pop(context, mode),
            ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted || choice == selected) return false;
  final ok = await ref.read(provider.notifier).save(choice);
  if (!ok && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Couldn’t save minimized messages. Try again.'),
      ),
    );
  }
  return ok;
}

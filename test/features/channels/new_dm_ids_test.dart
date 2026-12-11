import 'package:buzz/features/channels/channel_management_provider.dart';
import 'package:buzz/shared/theme/theme_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('a new DM stays first-send pending across a restart until the relay '
      'accepts its first message', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    ProviderContainer launch() => ProviderContainer(
      overrides: [savedPrefsProvider.overrideWithValue(prefs)],
    );

    final first = launch();
    first.read(newDmIdsProvider.notifier).add('dm');
    first.dispose();

    // The app restarts before the first message is sent.
    final second = launch();
    expect(second.read(newDmIdsProvider), {'dm'});
    second.read(newDmIdsProvider.notifier).sent('dm');
    second.dispose();

    final third = launch();
    addTearDown(third.dispose);
    expect(third.read(newDmIdsProvider), isEmpty);
  });
}

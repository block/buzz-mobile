import 'package:buzz/shared/theme/expressive.dart';
import 'package:buzz/shared/widgets/feedback_snackbar.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

import '../channels/channel_lookup.dart';
import '../channels/conversation_guard.dart';
import '../relay/relay_session_types.dart';
import '../theme/theme.dart';
import 'modal_presentation.dart';
import 'ios_text_editor.dart';

/// Opens the shared native iOS text form, with a Flutter sheet fallback.
Future<void> showTextEditor({
  required BuildContext context,
  required String title,
  required String initialValue,
  required String hintText,
  required Future<void> Function(String value) onSave,
  bool multiline = false,
  bool requireNonEmpty = false,
  ConversationCommunity? community,
  String keyPrefix = 'text-editor',
  bool Function(Object error)? shouldRetryOnError,
}) async {
  // A membership switch can replace the entire conversation pane navigator.
  final navigator = community == null
      ? null
      : Navigator.of(context, rootNavigator: true);
  final container = community == null
      ? null
      : ProviderScope.containerOf(context, listen: false);
  bool active() =>
      community == null ||
      (navigator!.mounted && community.matches(container!));
  var draft = initialValue;
  Future<void> save(String value) {
    if (!active()) throw ActiveCommunityChangedError('Community changed.');
    if (community != null) draft = value;
    return onSave(value);
  }

  if (defaultTargetPlatform == TargetPlatform.iOS) {
    bool canPresent() =>
        context.mounted && (ModalRoute.of(context)?.isCurrent ?? true);
    final sheetTheme = utilitySheetThemeData(Theme.of(context));
    try {
      final interrupted = await IosTextEditor.presentUntilSaved(
        title: title,
        initialValue: initialValue,
        placeholder: hintText,
        multiline: multiline,
        requireNonEmpty: requireNonEmpty,
        brightness: sheetTheme.brightness,
        pageBackgroundColor: sheetTheme.colorScheme.surface,
        containerBackgroundColor:
            sheetTheme.colorScheme.surfaceContainerHighest,
        onSave: navigator == null
            ? save
            : (value) async {
                if (!active()) await ChannelLookup.waitForNavigation(navigator);
                await save(value);
              },
        shouldRetryOnError: community == null
            ? shouldRetryOnError
            : (error) =>
                  error is! ActiveCommunityChangedError &&
                  active() &&
                  (shouldRetryOnError?.call(error) ?? true),
        canPresent: canPresent,
        onSaveError: () {
          if (canPresent()) {
            _showSaveError(context);
          }
        },
      );
      if (community == null || interrupted == null) return;
      // The native form has closed and its presenting route may be gone.
      // Keep the original value as the baseline so Save stays available.
      draft = interrupted;
    } on MissingPluginException {
      // Previews and older builds retain the complete Flutter fallback.
    } on PlatformException {
      // A temporary native presentation failure should not block editing.
    }
  }

  if (navigator != null && defaultTargetPlatform == TargetPlatform.iOS) {
    await ChannelLookup.waitForNavigation(navigator);
    if (!navigator.mounted) return;
  }
  if (!context.mounted && navigator?.mounted != true) return;
  await showBuzzModalBottomSheet<void>(
    context: context.mounted ? context : navigator!.context,
    title: title,
    routeSettings: community == null ? null : ConversationCommunity.editSheet,
    useRootNavigator: community != null,
    isScrollControlled: true,
    requestFocus: true,
    builder: (_) => _TextEditSheet(
      community: community,
      initialValue: initialValue,
      draft: draft,
      hintText: hintText,
      multiline: multiline,
      requireNonEmpty: requireNonEmpty,
      onSave: save,
      shouldRetryOnError: shouldRetryOnError,
      keyPrefix: keyPrefix,
    ),
  );
}

void _showSaveError(BuildContext context) {
  ScaffoldMessenger.of(context).showFeedbackSnackBar(
    const SnackBar(content: Text('Couldn’t save changes')),
    kind: ToastKind.error,
  );
}

class _TextEditSheet extends HookWidget {
  const _TextEditSheet({
    required this.community,
    required this.initialValue,
    required this.draft,
    required this.hintText,
    required this.multiline,
    required this.requireNonEmpty,
    required this.onSave,
    this.shouldRetryOnError,
    required this.keyPrefix,
  });

  final ConversationCommunity? community;
  final String keyPrefix;
  final String initialValue;
  final String draft;
  final String hintText;
  final bool multiline;
  final bool requireNonEmpty;
  final Future<void> Function(String value) onSave;
  final bool Function(Object error)? shouldRetryOnError;

  @override
  Widget build(BuildContext context) {
    final controller = useTextEditingController(text: draft);
    useListenable(controller);
    final isSaving = useState(false);
    final error = useState<String?>(null);
    final trimmed = controller.text.trim();
    final hasChanges =
        trimmed != initialValue.trim() &&
        (!requireNonEmpty || trimmed.isNotEmpty);

    void dismiss() {
      if (community == null) {
        Navigator.of(context).pop();
      } else {
        ConversationCommunity.dismissEditor(context);
      }
    }

    Future<void> save() async {
      if (!hasChanges || isSaving.value) return;
      isSaving.value = true;
      error.value = null;
      try {
        await onSave(controller.text);
        if (context.mounted) dismiss();
      } catch (saveError) {
        if (!context.mounted) return;
        if (shouldRetryOnError?.call(saveError) == false) {
          dismiss();
          return;
        }
        error.value = 'Couldn’t save changes';
      } finally {
        if (context.mounted) isSaving.value = false;
      }
    }

    final editor = SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          Grid.gutter,
          Grid.xxs,
          Grid.gutter,
          MediaQuery.viewInsetsOf(context).bottom + Grid.xs,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              key: ValueKey('$keyPrefix-input'),
              controller: controller,
              autofocus: true,
              enabled: !isSaving.value,
              minLines: multiline ? (expressiveAndroid ? 5 : 4) : 1,
              maxLines: multiline ? 6 : 1,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: multiline
                  ? TextInputAction.newline
                  : TextInputAction.done,
              onSubmitted: multiline ? null : (_) => unawaited(save()),
              decoration: editorField(hintText),
            ),
            if (error.value != null) ...[
              const SizedBox(height: Grid.xxs),
              Text(
                error.value!,
                style: context.textTheme.bodySmall?.copyWith(
                  color: context.colors.error,
                ),
              ),
            ],
            const SizedBox(height: Grid.xs),
            FilledButton(
              key: ValueKey('$keyPrefix-save'),
              onPressed: hasChanges && !isSaving.value ? save : null,
              child: Text(isSaving.value ? 'Saving…' : 'Save'),
            ),
          ],
        ),
      ),
    );
    final opening = community;
    if (opening == null) return editor;
    return Consumer(
      builder: (_, ref, _) =>
          opening.active(ref) ? editor : opening.pausedEditor,
    );
  }
}

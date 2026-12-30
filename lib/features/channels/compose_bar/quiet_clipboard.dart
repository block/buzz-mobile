part of '../compose_bar.dart';

/// Copying a quiet chip, as on desktop, writes it as it was picked,
/// `@.Name`, so pasting it anywhere names the person without notifying them.
/// Paste reads that text as it reads any other.
extension _QuietClipboard on _MarkdownEditingController {
  /// The selected text with each quiet name wholly in it spelled `@.Name`,
  /// or null when the selection holds none. A quiet name is a quiet chip or
  /// a typed name of someone the draft names quietly ([quietTextRanges]),
  /// and a selection never ends inside a chip. Every `@` in a label gets
  /// the dot, as a saved draft spells it ([quietNameDots]), so a label such
  /// as `Sam @Bob` can't paste back as a typed `@Bob` that notifies him.
  String? get _quietSelectionText {
    final selection = value.selection;
    if (!selection.isValid || selection.isCollapsed) return null;
    final dots = [
      for (final range in quietTextRanges(text, [
        for (final mention in bindings) mention.toDraft(),
      ], quietKeys))
        if (selection.start <= range.start && range.end <= selection.end)
          ...quietNameDots(text, range.start, range.end),
    ]..sort();
    if (dots.isEmpty) return null;
    final out = StringBuffer();
    var from = selection.start;
    for (final dot in dots) {
      out
        ..write(text.substring(from, dot))
        ..write('.');
      from = dot;
    }
    return (out..write(text.substring(from, selection.end))).toString();
  }

  /// Copies, or with [cut] cuts, a selection holding a quiet chip. Returns
  /// false, doing nothing, for any other selection, which copies as usual.
  bool copyQuietly({required bool cut}) {
    final copied = _quietSelectionText;
    if (copied == null) return false;
    unawaited(Clipboard.setData(ClipboardData(text: copied)));
    if (cut) {
      final selection = value.selection;
      value = TextEditingValue(
        text: text.replaceRange(selection.start, selection.end, ''),
        selection: TextSelection.collapsed(offset: selection.start),
      );
    }
    return true;
  }
}

/// The controller of [editable] when its selection holds a quiet chip, so
/// its menu's Copy and Cut must spell it `@.Name`.
_MarkdownEditingController? _quietCopySource(EditableTextState editable) =>
    switch (editable.widget.controller) {
      final _MarkdownEditingController controller
          when controller._quietSelectionText != null =>
        controller,
      _ => null,
    };

/// Copy and Cut from the keyboard, spelling quiet chips `@.Name`; any other
/// selection goes to the field's own action.
class _QuietCopyAction extends ContextAction<CopySelectionTextIntent> {
  _QuietCopyAction(this.controller, {required this.readOnly});

  final _MarkdownEditingController controller;
  final bool readOnly;

  @override
  bool isEnabled(CopySelectionTextIntent intent, [BuildContext? context]) =>
      callingAction?.isEnabled(intent) ?? true;

  @override
  Object? invoke(CopySelectionTextIntent intent, [BuildContext? context]) {
    if (controller.copyQuietly(cut: intent.collapseSelection && !readOnly)) {
      return null;
    }
    return callingAction?.invoke(intent);
  }
}

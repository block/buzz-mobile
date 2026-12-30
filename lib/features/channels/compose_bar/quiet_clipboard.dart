part of '../compose_bar.dart';

/// Copying a quiet chip, as on desktop, writes it as it was picked,
/// `@.Name`, so pasting it anywhere names the person without notifying them.
/// Paste reads that text as it reads any other.
extension _QuietClipboard on _MarkdownEditingController {
  /// The selected text with each quiet chip in it spelled `@.Name`, or null
  /// when the selection holds no quiet chip. A selection never ends inside
  /// a chip, so each one is wholly in or out. Every `@` in a chip's label
  /// gets the dot, so a label such as `Sam @Bob` can't paste back as a
  /// typed `@Bob` that notifies him.
  String? get _quietSelectionText {
    final selection = value.selection;
    if (!selection.isValid || selection.isCollapsed) return null;
    final dots = [
      for (final mention in bindings)
        if (mention.quiet &&
            selection.start <= mention.start &&
            mention.end <= selection.end)
          for (var at = mention.start; at < mention.end; at++)
            if (text.codeUnitAt(at) == 0x40 /* @ */ ) at + 1,
    ];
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

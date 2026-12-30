part of '../compose_bar.dart';

/// Text that already ends a link: whitespace, or closing punctuation and
/// Markdown delimiters followed by whitespace or the end of the text.
final _existingBoundary = RegExp(r'[.,!?:;)\]}*_~]*(?:\s|$)');

/// The space [_MarkdownEditingController.formatUserEdit] adds after a link
/// pasted on its own.
extension _ComposerPastedLinks on _MarkdownEditingController {
  /// Adds a space after a link pasted on its own, so it becomes a chip
  /// straight away. Pasted text with anything besides one link that renders
  /// as a chip, a link that already has a boundary after it (including a
  /// closing Markdown delimiter), and Undo or Redo back to an earlier value
  /// are unchanged.
  TextEditingValue _spaceAfterPastedLink(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final oldSelection = oldValue.selection;
    if (!oldSelection.isValid ||
        (newValue.composing.isValid && !newValue.composing.isCollapsed)) {
      return newValue;
    }
    final oldText = oldValue.text;
    final newText = newValue.text;
    final start = oldSelection.start;
    final end = oldSelection.end;
    final insertedEnd = newText.length - (oldText.length - end);
    if (insertedEnd - start < 2 ||
        !newText.startsWith(oldText.substring(0, start)) ||
        !newText.endsWith(oldText.substring(end))) {
      return newValue;
    }
    final inserted = newText.substring(start, insertedEnd);
    final match = _MarkdownEditingController._linkPattern.matchAsPrefix(
      inserted,
    );
    if (match == null ||
        _composerLinkPresentation(inserted) == null ||
        _MarkdownEditingController._isInCode(newText, start, insertedEnd) ||
        match.end != inserted.length ||
        _MarkdownEditingController._linkTrailingPunctuation.hasMatch(
          inserted,
        ) ||
        (insertedEnd < newText.length &&
            (_existingBoundary.matchAsPrefix(newText, insertedEnd) != null ||
                _renderedLinkRanges(
                  newText,
                  0,
                ).contains(TextRange(start: start, end: insertedEnd))))) {
      return newValue;
    }
    return TextEditingValue(
      text: newText.replaceRange(insertedEnd, insertedEnd, ' '),
      selection: TextSelection.collapsed(offset: insertedEnd + 1),
    );
  }
}

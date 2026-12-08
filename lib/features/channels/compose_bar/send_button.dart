part of '../compose_bar.dart';

class _SendButton extends StatelessWidget {
  final bool isSending;
  final bool isDisabled;
  final VoidCallback onTap;
  final double dimension;
  static const size = 36.0;

  const _SendButton({
    required this.isSending,
    required this.onTap,
    this.isDisabled = false,
    this.dimension = size,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: dimension,
      height: dimension,
      child: IconButton(
        tooltip: 'Send',
        onPressed: (isSending || isDisabled)
            ? null
            : () => _runComposerAction(onTap),
        style: IconButton.styleFrom(
          backgroundColor: ChatColors.of(context).outgoing,
          disabledBackgroundColor: context.colors.surfaceContainerHighest,
          shape: const CircleBorder(),
        ),
        padding: EdgeInsets.zero,
        icon: isSending
            ? BuzzLoadingIndicator(
                size: 18,
                color: ChatColors.of(context).foreground,
                semanticLabel: 'Sending message',
              )
            : Icon(
                BuzzIcons.arrowUp,
                size: defaultTargetPlatform == TargetPlatform.android ? 24 : 18,
                color: isDisabled
                    ? context.colors.onSurfaceVariant
                    : ChatColors.of(context).foreground,
              ),
      ),
    );
  }
}

String _formatUploadError(Object error) => relayErrorText(error);

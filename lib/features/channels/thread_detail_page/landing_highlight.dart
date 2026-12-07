part of '../thread_detail_page.dart';

/// The linked reply [messageId] to highlight once the route finishes opening
/// and the target is laid out ([targetReady]); cleared after the highlight.
ValueNotifier<String?> _useLandingHighlight(
  BuildContext context, {
  required String? messageId,
  required bool targetReady,
}) {
  final routeAnimation = ModalRoute.of(context)?.animation;
  final reducedLandingHighlightMotion = MediaQuery.disableAnimationsOf(context);
  final highlightedMessageId = useState<String?>(null);
  useEffect(() {
    if (messageId == null || !targetReady) {
      return null;
    }
    var disposed = false;
    Timer? revealTimer;
    Timer? dismissTimer;

    void revealHighlight() {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (disposed) return;
        revealTimer = Timer(_landingHighlightDelay, () {
          if (disposed) return;
          highlightedMessageId.value = messageId;
          dismissTimer = Timer(
            _landingHighlightDuration +
                (reducedLandingHighlightMotion
                    ? Duration.zero
                    : _landingHighlightTransitionDuration),
            () {
              if (!disposed) highlightedMessageId.value = null;
            },
          );
        });
      });
    }

    void handleRouteStatus(AnimationStatus status) {
      if (status != AnimationStatus.completed) return;
      routeAnimation?.removeStatusListener(handleRouteStatus);
      revealHighlight();
    }

    if (routeAnimation == null ||
        routeAnimation.status == AnimationStatus.completed) {
      revealHighlight();
    } else {
      routeAnimation.addStatusListener(handleRouteStatus);
    }

    return () {
      disposed = true;
      routeAnimation?.removeStatusListener(handleRouteStatus);
      revealTimer?.cancel();
      dismissTimer?.cancel();
    };
  }, [messageId, targetReady, reducedLandingHighlightMotion, routeAnimation]);
  return highlightedMessageId;
}

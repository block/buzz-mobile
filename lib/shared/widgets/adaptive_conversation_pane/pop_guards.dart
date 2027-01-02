part of '../adaptive_conversation_pane.dart';

final _pinPopGuards = <Route<dynamic>, Set<bool Function()>>{};
final _coverGuards = <Route<dynamic>, Set<bool Function()>>{};

/// Keeps pin navigation from discarding transient composer state on this route.
/// [lostWhenCovered] is work that covering the route discards too, like a
/// recording; it also keeps the route. A root sheet passes [sheetOwner] so
/// the opening pane can still check the guard before replacing the chat.
void usePinPopGuard(
  BuildContext context,
  bool Function() shouldKeepRoute, {
  bool Function()? lostWhenCovered,
  ConversationPaneController? sheetOwner,
}) {
  final route = ModalRoute.of(context);
  final current = useRef(shouldKeepRoute)..value = shouldKeepRoute;
  final covered = useRef(lostWhenCovered)..value = lostWhenCovered;
  useEffect(() {
    if (route == null) return null;
    bool lost() => covered.value?.call() ?? false;
    bool guard() => current.value() || lost();
    void add(Map<Route<dynamic>, Set<bool Function()>> to, bool Function() g) =>
        (to[route] ??= {}).add(g);
    void remove(Map<Route<dynamic>, Set<bool Function()>> from, Object g) {
      final guards = from[route]?..remove(g);
      if (guards != null && guards.isEmpty) from.remove(route);
    }

    sheetOwner?._rootSheetGuards.add(guard);
    add(_pinPopGuards, guard);
    add(_coverGuards, lost);
    return () {
      sheetOwner?._rootSheetGuards.remove(guard);
      remove(_pinPopGuards, guard);
      remove(_coverGuards, lost);
    };
  }, [route, sheetOwner]);
}

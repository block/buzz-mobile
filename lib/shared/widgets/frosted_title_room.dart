part of 'frosted_app_bar.dart';

/// The room a centered title has between the bar's leading control and its
/// actions, which the layout delegate measures before it lays out the title.
///
/// The title may use whatever room the leading and actions leave free. It
/// stays centered whenever it fits between equal side margins, and slides
/// toward the narrower side only when centering would clip it, so a long or
/// large-text title isn't cut short by an uneven header. A title that fills
/// the room it's given keeps the equal margins, so it stays centered as well
/// (see [_TitleFit]).
class _TitleRoom {
  /// Where the title row starts in the bar's content, past its inset.
  double rowStart = 0;

  /// The title row's width, zero until it's laid out.
  double width = 0;

  /// The leading control's width and the gap after it, if there is one.
  double left = 0;

  /// The actions' width and the gap before them, if there are any.
  double right = 0;
  double actionsWidth = 0;
  double centerOffset = 0;

  /// How far below the row's top its controls reach.
  double controlsBottom = 0;

  bool get measured => width > 0;

  /// The width between the leading control and the actions.
  double get freeWidth => max(0.0, width - left - right);

  /// The width between equal side margins.
  double get symmetricWidth =>
      measured ? max(0.0, width - 2 * max(left, right)) : double.infinity;

  /// Where a title [titleWidth] wide starts in the title row.
  double titleX(double titleWidth) {
    final centeredX =
        (width - titleWidth) / 2 +
        min(
          centerOffset,
          max(0.0, (width - titleWidth) / 2 - actionsWidth - Grid.xs),
        );
    return centeredX.clamp(left, max(left, width - right - titleWidth));
  }
}

final _titleRooms = Expando<_TitleRoom>('title room');

class _TitleRoomScope extends InheritedWidget {
  const _TitleRoomScope({required this.room, required super.child});

  final _TitleRoom room;

  @override
  bool updateShouldNotify(_TitleRoomScope oldWidget) =>
      !identical(room, oldWidget.room);
}

/// A bar's large title, collapsing into its centered title as [progress]
/// goes from 0 to 1, for [FrostedAppBar.titleOverlay].
///
/// Place it across the bar's full width, in the band the title moves through,
/// whose top is [top] below the bar's toolbar row top. At rest the band sits
/// right below the toolbar row, which is [toolbarHeight] tall, and is
/// [restHeight] tall; the title starts there at the bar's gutter. As it rises
/// toward the row, the room it may use eases from the gutters to the room
/// between the row's leading control and actions, reaching it just as the
/// title reaches the row, so it keeps clear of them without a jump. At 1 it
/// ends exactly where the bar places its centered title.
class FrostedCollapsingTitle extends SingleChildRenderObjectWidget {
  const FrostedCollapsingTitle({
    super.key,
    required this.progress,
    required this.top,
    required this.toolbarHeight,
    required this.restHeight,
    required super.child,
  });

  final double progress;
  final double top;
  final double toolbarHeight;
  final double restHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderCollapsingTitle(
        room: _roomOf(context),
        progress: progress,
        top: top,
        toolbarHeight: toolbarHeight,
        restHeight: restHeight,
      );

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderCollapsingTitle)
      ..room = _roomOf(context)
      ..progress = progress
      ..top = top
      ..toolbarHeight = toolbarHeight
      ..restHeight = restHeight;
  }

  static _TitleRoom _roomOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TitleRoomScope>()?.room ??
      _TitleRoom();
}

class _RenderCollapsingTitle extends RenderShiftedBox {
  _RenderCollapsingTitle({
    required _TitleRoom room,
    required double progress,
    required double top,
    required double toolbarHeight,
    required double restHeight,
  }) : _room = room,
       _progress = progress,
       _top = top,
       _toolbarHeight = toolbarHeight,
       _restHeight = restHeight,
       super(null);

  _TitleRoom _room;
  set room(_TitleRoom value) {
    if (identical(value, _room)) return;
    _room = value;
    markNeedsLayout();
  }

  double _progress;
  set progress(double value) {
    if (value == _progress) return;
    _progress = value;
    markNeedsLayout();
  }

  double _top;
  set top(double value) {
    if (value == _top) return;
    _top = value;
    markNeedsLayout();
  }

  double _toolbarHeight;
  set toolbarHeight(double value) {
    if (value == _toolbarHeight) return;
    _toolbarHeight = value;
    markNeedsLayout();
  }

  double _restHeight;
  set restHeight(double value) {
    if (value == _restHeight) return;
    _restHeight = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final child = this.child;
    if (child == null) return;
    final room = _room;
    final restStart = Grid.gutter;
    final restEnd = max(restStart, size.width - Grid.gutter);
    BoxConstraints within(double start, double end) =>
        BoxConstraints(maxWidth: max(0.0, end - start), maxHeight: size.height);
    child.layout(within(restStart, restEnd), parentUsesSize: true);
    // How far the title has risen toward the row's controls: 0 at rest,
    // where its top sits half its band's slack below the row, and 1 once it
    // reaches the controls' bottom edge.
    final titleTop = _top + (size.height - child.size.height) / 2;
    final restTop = _toolbarHeight + (_restHeight - child.size.height) / 2;
    final approach = restTop - room.controlsBottom;
    final reach = !room.measured
        ? 0.0
        : approach > precisionErrorTolerance
        ? (1 - (titleTop - room.controlsBottom) / approach)
              .clamp(0.0, 1.0)
              .toDouble()
        : titleTop < room.controlsBottom - precisionErrorTolerance
        ? 1.0
        : 0.0;
    double ease(double from, double to) => from + (to - from) * reach;
    final start = ease(restStart, room.rowStart + room.left);
    final end = max(
      start,
      ease(restEnd, room.rowStart + room.width - room.right),
    );
    if (reach > 0) child.layout(within(start, end), parentUsesSize: true);
    final y = (size.height - child.size.height) / 2;
    final width = child.size.width;
    final collapsedX = room.measured
        ? room.rowStart + room.titleX(width)
        : restStart;
    final x = (restStart + (collapsedX - restStart) * _progress)
        .clamp(start, max(start, end - width))
        .toDouble();
    (child.parentData! as BoxParentData).offset = Offset(x, y);
  }
}

/// Lays out a centered title in all the room it's offered, and again between
/// equal side margins if it fills that room.
///
/// A title sized to its content that only fits in the extra room keeps it, so
/// it can slide aside rather than be cut short. One that fills its room, such
/// as a conversation title that centers its own content, keeps the equal
/// margins so its center stays the bar's. Plain text titles skip this, since
/// text fills its room only when it's too long for it.
class _TitleFit extends SingleChildRenderObjectWidget {
  const _TitleFit({required this.room, required super.child});

  final _TitleRoom room;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderTitleFit(room);

  @override
  void updateRenderObject(BuildContext context, _RenderTitleFit renderObject) {
    renderObject.room = room;
  }
}

class _RenderTitleFit extends RenderProxyBox {
  _RenderTitleFit(this._room);

  _TitleRoom _room;
  set room(_TitleRoom value) {
    if (identical(value, _room)) return;
    _room = value;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    final symmetric = _room.symmetricWidth;
    if (symmetric < constraints.maxWidth &&
        child.size.width >= constraints.maxWidth - precisionErrorTolerance) {
      child.layout(
        constraints.copyWith(
          minWidth: min(constraints.minWidth, symmetric),
          maxWidth: symmetric,
        ),
        parentUsesSize: true,
      );
    }
    size = constraints.constrain(child.size);
  }
}

IosNavigationAction? _nativeAction(Widget? widget) {
  if (widget is Padding) return _nativeAction(widget.child);
  if (widget is SizedBox) return _nativeAction(widget.child);
  if (widget is IosGlassNavigationAction) {
    return IosNavigationAction(
      label: widget.label,
      onPressed: widget.isBusy ? null : widget.onPressed,
    );
  }
  if (widget is IosGlassNavigationButton) {
    final symbol = switch (widget.icon) {
      IosGlassNavigationIcon.plus => 'plus',
      IosGlassNavigationIcon.send => 'arrow.up',
      IosGlassNavigationIcon.microphone => 'mic',
      IosGlassNavigationIcon.more => 'ellipsis',
      IosGlassNavigationIcon.bell => 'bell',
      IosGlassNavigationIcon.search => 'magnifyingglass',
      IosGlassNavigationIcon.filter => 'line.3.horizontal.decrease',
      IosGlassNavigationIcon.trash => 'trash',
      IosGlassNavigationIcon.reply => 'arrowshape.turn.up.left',
      IosGlassNavigationIcon.back => 'chevron.backward',
      IosGlassNavigationIcon.close => 'xmark',
      IosGlassNavigationIcon.check => 'checkmark',
      IosGlassNavigationIcon.camera => 'camera',
      IosGlassNavigationIcon.photoLibrary => 'photo.on.rectangle',
      IosGlassNavigationIcon.palette => 'paintpalette',
      IosGlassNavigationIcon.droplet => 'drop',
      IosGlassNavigationIcon.emoji => 'face.smiling',
      IosGlassNavigationIcon.person => 'person',
      IosGlassNavigationIcon.frame => 'crop',
      IosGlassNavigationIcon.rotateCamera =>
        'arrow.triangle.2.circlepath.camera',
      IosGlassNavigationIcon.shutter => 'circle',
      IosGlassNavigationIcon.colorSwatch => 'circle.fill',
      IosGlassNavigationIcon.sun => 'sun.max',
      IosGlassNavigationIcon.moon => 'moon',
      IosGlassNavigationIcon.systemAppearance => 'circle.lefthalf.filled',
    };
    return IosNavigationAction(
      label: widget.label ?? widget.semanticLabel,
      symbol: widget.label == null ? symbol : null,
      selected: widget.isSelected,
      onPressed: widget.isBusy ? null : widget.onPressed,
    );
  }
  if (widget is IconButton) {
    final icon = widget.icon is Icon ? (widget.icon as Icon).icon : null;
    final symbol = icon == BuzzIcons.x
        ? 'xmark'
        : icon == BuzzIcons.chevronLeft || icon == BuzzIcons.arrowLeft
        ? 'chevron.backward'
        : icon == BuzzIcons.users
        ? 'person.2'
        : 'ellipsis';
    return IosNavigationAction(
      label: widget.tooltip ?? 'Action',
      symbol: symbol,
      onPressed: widget.onPressed,
    );
  }
  if (widget is ButtonStyleButton && widget.child is Text) {
    return IosNavigationAction(
      label: (widget.child as Text).data ?? '',
      onPressed: widget.onPressed,
    );
  }
  return null;
}

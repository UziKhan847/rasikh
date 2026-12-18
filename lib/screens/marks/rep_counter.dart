import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/l10n.dart';
import '../../core/marks/marks_model.dart';
import '../../core/marks/marks_store.dart';
import '../../core/settings.dart';
import '../../core/follow/follow_session.dart' show kFollowSupported;
import '../../core/theme.dart';
import '../../ui/app_icons.dart';
import '../../ui/repeat_number.dart';
import 'review_listen.dart';

export 'review_listen.dart' show canCountReps;

/// The targets offered for moving on by itself (0: off).
const kRepTargets = [0, 3, 5, 7, 10];

Timer? _moveOn;

/// One more repetition of [m] (the ring's tap, or Enter). At the target
/// ([AppSettings.reviewRepTarget]), [onTarget] a moment later, if [stillOn]
/// says it's still the one shown. Counting by ear ([listen]), the round's
/// count is what reaches it.
void countRep(MarksStore store, Mark m, AppSettings? s,
    {VoidCallback? onTarget, bool Function()? stillOn, ReviewListen? listen}) {
  if (!canCountReps(store, m)) return;
  store.addRep(m);
  if (s?.haptics ?? true) HapticFeedback.selectionClick();
  if (listen?.on ?? false) return listen!.tap(1);
  final target = s?.reviewRepTarget ?? 0;
  if (target > 0 && store.repsOf(m).today == target) {
    // A moment to see the ring full, then on.
    _moveOn?.cancel();
    _moveOn = Timer(const Duration(milliseconds: 450), () {
      if (stillOn?.call() ?? true) onTarget?.call();
    });
  }
}

/// One fewer today (Shift+Enter), if there were any.
void uncountRep(MarksStore store, Mark m, {ReviewListen? listen}) {
  if (!canCountReps(store, m) || store.repsOf(m).today <= 0) return;
  store.addRep(m, by: -1);
  listen?.tap(-1);
}

/// Reviewing: how many times [mark] has been recited over today — a tap
/// one more, held (or right-clicked) one fewer, today back to 0, or the
/// target. With a target, a ring fills towards it; reaching it calls
/// [onTarget] (on to the next mark). Read-only for one who can't mark the
/// book (a checker): they see the count.
class RepCounter extends StatefulWidget {
  final MarksStore store;
  final Mark? mark;
  final Color ink, sub, accent;
  final VoidCallback? onTarget;

  /// Counting by ear: the ring shows this round, under a microphone.
  final ReviewListen? listen;
  final double size;
  const RepCounter({
    super.key,
    required this.store,
    required this.mark,
    required this.ink,
    required this.sub,
    required this.accent,
    this.onTarget,
    this.listen,
    this.size = 40,
  });

  @override
  State<RepCounter> createState() => _RepCounterState();
}

class _RepCounterState extends State<RepCounter> {
  bool get _canCount {
    final m = widget.mark;
    return m != null && canCountReps(widget.store, m);
  }

  void _tap(AppSettings? s) {
    final m = widget.mark;
    if (m == null) return;
    // Moved on by hand meanwhile (another mark, or gone): not on from it.
    countRep(widget.store, m, s,
        onTarget: widget.onTarget, stillOn: () => mounted && widget.mark?.id == m.id,
        listen: widget.listen);
  }

  Future<void> _menu(BuildContext context, AppSettings? s) async {
    final m = widget.mark;
    if (m == null || !_canCount) return;
    final l = context.l10n;
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (box == null || overlay == null) return;
    final at = box.localToGlobal(Offset.zero, ancestor: overlay);
    final target = s?.reviewRepTarget ?? 0;
    final today = widget.store.repsOf(m).today;
    final v = await showMenu<Object>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, overlay.size.width - at.dx - box.size.width,
          overlay.size.height - at.dy),
      items: [
        if (widget.listen != null && kFollowSupported) ...[
          CheckedPopupMenuItem<Object>(
            key: const ValueKey('rep-listen'),
            value: 'listen',
            checked: widget.listen!.on,
            child: Text(l.rpListen),
          ),
          const PopupMenuDivider(),
        ],
        PopupMenuItem<Object>(
            key: const ValueKey('rep-less'),
            value: 'less',
            enabled: today > 0,
            child: Text(l.rpOneLess)),
        PopupMenuItem<Object>(
            key: const ValueKey('rep-reset'),
            value: 'reset',
            enabled: today > 0,
            child: Text(l.rpResetToday)),
        if (s != null) ...[
          const PopupMenuDivider(),
          PopupMenuItem<Object>(enabled: false, child: Text(l.rpTarget)),
          for (final n in kRepTargets)
            CheckedPopupMenuItem<Object>(
              key: ValueKey('rep-target-$n'),
              value: n,
              checked: n == target,
              child: Text(n == 0 ? l.rpTargetOff : l.rpTargetN(n)),
            ),
          CheckedPopupMenuItem<Object>(
            key: const ValueKey('rep-target-other'),
            value: 'other',
            checked: !kRepTargets.contains(target),
            child: Text(kRepTargets.contains(target)
                ? l.rpOther
                : '${l.rpOther} (${l.rpTargetN(target)})'),
          ),
        ],
      ],
    );
    if (v == 'less') {
      uncountRep(widget.store, m, listen: widget.listen);
    } else if (v == 'reset') {
      widget.store.resetRepsToday(m);
      widget.listen?.reset();
    } else if (v == 'listen') {
      if (context.mounted) await widget.listen?.toggle(context);
    } else if (v == 'other' && s != null) {
      if (!context.mounted) return;
      final n = await askRepeatNumber(context, now: target == 0 ? null : target);
      if (n != null) s.update(() => s.reviewRepTarget = n);
    } else if (v is int && s != null) {
      s.update(() => s.reviewRepTarget = v);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.maybeOf(context);
    final m = widget.mark;
    final (:today, :total) = m == null ? (today: 0, total: 0) : widget.store.repsOf(m);
    final target = s?.reviewRepTarget ?? 0;
    final hears = widget.listen?.on ?? false;
    final shown = hears ? widget.listen!.round : today;
    final can = _canCount;
    final colour = m == null ? widget.sub.withValues(alpha: .5) : widget.ink;
    return Tooltip(
      message: context.l10n.rpTip(today, total),
      child: InkWell(
        key: const ValueKey('rep-counter'),
        customBorder: const CircleBorder(),
        onTap: can ? () => _tap(s) : null,
        onLongPress: can ? () => _menu(context, s) : null,
        onSecondaryTap: can ? () => _menu(context, s) : null,
        child: SizedBox.square(
          dimension: widget.size,
          child: CustomPaint(
            painter: _Ring(
              progress: target > 0 ? math.min(1, shown / target) : 0,
              track: widget.sub.withValues(alpha: .3),
              fill: widget.accent,
            ),
            child: Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
              if (hears)
                Icon(AppIcons.mic,
                    key: const ValueKey('rep-mic'), size: 11, color: widget.accent),
              Text(
                target > 0 ? '$shown/$target' : '$shown',
                key: const ValueKey('rep-count'),
                style: uiStyle(context,
                    size: target > 0 && target >= 10 ? 11 : (hears ? 11.5 : 13.5),
                    weight: FontWeight.w700,
                    height: hears ? 1.1 : null,
                    color: shown > 0 ? widget.accent : colour),
              ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// The counter's circle: a thin track, filled clockwise towards the target.
class _Ring extends CustomPainter {
  final double progress;
  final Color track, fill;
  _Ring({required this.progress, required this.track, required this.fill});

  @override
  void paint(Canvas canvas, Size size) {
    const w = 2.5;
    final r = Rect.fromLTWH(w, w, size.width - 2 * w, size.height - 2 * w);
    canvas.drawOval(
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = w
          ..color = track);
    if (progress > 0) {
      canvas.drawArc(
          r,
          -math.pi / 2,
          2 * math.pi * progress,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = w
            ..strokeCap = StrokeCap.round
            ..color = fill);
    }
  }

  @override
  bool shouldRepaint(_Ring old) =>
      old.progress != progress || old.track != track || old.fill != fill;
}

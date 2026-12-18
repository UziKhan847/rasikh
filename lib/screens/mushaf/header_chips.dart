import 'package:material_ui/material_ui.dart';


/// A small toggle in the line above the text, like the view switch beside it:
/// the muṣḥaf's and the Reader's, each in its own colours.
class HeaderChip extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final void Function(BuildContext anchor) onTap;
  final bool on;
  final Color track, onTrack, ink;

  /// Drawn for [icon], in the colour it's given.
  final Widget Function(Color ink)? drawn;
  const HeaderChip({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.on = false,
    required this.track,
    required this.onTrack,
    required this.ink,
    this.drawn,
  });

  @override
  Widget build(BuildContext context) => Material(
        type: MaterialType.transparency,
        child: Tooltip(
          message: tooltip,
          child: Builder(
            builder: (anchor) => Material(
              color: on ? onTrack : track,
              borderRadius: BorderRadius.circular(18),
              child: InkWell(
                borderRadius: BorderRadius.circular(18),
                onTap: () => onTap(anchor),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  child: drawn?.call(on ? ink : ink.withValues(alpha: .65)) ??
                      Icon(icon, size: 13, color: on ? ink : ink.withValues(alpha: .65)),
                ),
              ),
            ),
          ),
        ),
      );
}

import 'package:material_ui/material_ui.dart';

import '../core/marks/marks_model.dart';
import '../core/theme.dart';
import 'app_icons.dart';

/// A mark book's badge: the open book on a soft rounded tile in the app's
/// accent, as an account's is its initial in a circle. [on]: the book in use.
class BookCover extends StatelessWidget {
  final MarkBook book;
  final String name;
  final double height;
  final bool on;
  const BookCover(
      {super.key, required this.book, required this.name, this.height = 30, this.on = false});

  @override
  Widget build(BuildContext context) {
    final p = pal(context);
    return ExcludeSemantics(
      child: Container(
        width: height,
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: p.acc.withValues(alpha: on ? .2 : .1),
          borderRadius: BorderRadius.circular(height * .28),
        ),
        child: Icon(AppIcons.mushaf, size: height * .55, color: p.acc),
      ),
    );
  }
}

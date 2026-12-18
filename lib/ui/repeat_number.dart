import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/l10n.dart';

/// The most times one can ask for.
const kMaxRepeat = 100;

/// Asks for a number of times (1 to [kMaxRepeat]); null if left.
Future<int?> askRepeatNumber(BuildContext context, {int? now}) => showDialog<int>(
      context: context,
      builder: (_) => _Ask(now: now),
    );

class _Ask extends StatefulWidget {
  final int? now;
  const _Ask({this.now});

  @override
  State<_Ask> createState() => _AskState();
}

class _AskState extends State<_Ask> {
  late final _text = TextEditingController(text: widget.now == null ? '' : '${widget.now}');

  int? get _n {
    final n = int.tryParse(_text.text);
    return n == null || n < 1 || n > kMaxRepeat ? null : n;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(context.l10n.rpHowMany),
        content: TextField(
          key: const ValueKey('repeat-number'),
          controller: _text,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [
            FilteringTextInputFormatter.digitsOnly,
            LengthLimitingTextInputFormatter(3),
          ],
          decoration: const InputDecoration(hintText: '1 – $kMaxRepeat'),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) {
            if (_n case final n?) Navigator.pop(context, n);
          },
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.cancel)),
          TextButton(
            key: const ValueKey('repeat-number-ok'),
            onPressed: _n == null ? null : () => Navigator.pop(context, _n),
            child: Text(context.l10n.nbDone),
          ),
        ],
      );
}

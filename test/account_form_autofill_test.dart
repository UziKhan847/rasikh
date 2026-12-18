import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/l10n/app_localizations.dart';
import 'package:rasikh/screens/marks/sync_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// On Android a password manager's pop-up takes the keyboard with it when it
/// closes at the first letter, so the account form asks for none there.
void main() {
  testWidgets('no autofill in the account form on Android', (t) async {
    SharedPreferences.setMockInitialValues({});
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    final s = AppSettings();
    await t.pumpWidget(SettingsScope(
      settings: s,
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (c) => TextButton(
                onPressed: () => showAccountSheet(c, signUp: true),
                child: const Text('open')),
          ),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    final fields = t.widgetList<EditableText>(find.byType(EditableText));
    expect(fields.length, greaterThanOrEqualTo(5));
    final android = defaultTargetPlatform == TargetPlatform.android;
    for (final f in fields) {
      expect(f.autofillHints, android ? isNull : isNotEmpty);
    }
  },
      variant: const TargetPlatformVariant(
          {TargetPlatform.android, TargetPlatform.iOS}));
}

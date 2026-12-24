import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/providers.dart';
import 'package:youpipe/ui/language.dart';

void main() {
  test('the app follows a supported device language and defaults to English', () {
    expect(resolveDeviceLanguage(const [Locale('es', 'CO')]), 'es');
    expect(resolveDeviceLanguage(const [Locale('fr'), Locale('es', 'MX')]), 'es');
    expect(resolveDeviceLanguage(const [Locale('fr')]), 'en');
    expect(resolveDeviceLanguage(const []), 'en');
  });

  test('an explicit language overrides the device and system mode restores it', () {
    const settings = AppSettings(deviceLanguage: 'es');
    final english = settings.copyWith(language: AppLanguage.en);
    expect(settings.hl, 'es');
    expect(english.hl, 'en');
    expect(english.copyWith(language: AppLanguage.system).hl, 'es');
    expect(const AppSettings(language: AppLanguage.es).hl, 'es');
  });

  testWidgets('Spanish localizes app text and Material controls', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('es'),
        supportedLocales: const [Locale('en'), Locale('es')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Builder(
          builder: (context) => Column(
            children: [Text(context.vv('Settings')), Text(MaterialLocalizations.of(context).closeButtonTooltip)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Configuración'), findsOneWidget);
    expect(find.text('Cerrar'), findsOneWidget);
  });
}

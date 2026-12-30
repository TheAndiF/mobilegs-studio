import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobilegs/main.dart';
import 'package:mobilegs/service.dart';
import 'package:mobilegs/ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CaptureApi extends StudioApi {
  CaptureApi() : super('http://localhost', '');
  @override
  Future<dynamic> json(String verb, String path, [Object? data]) async {
    expect([verb, path], ['GET', '/capture-limits']);
    return {
      'images': ['.jpg'],
      'videos': ['.mp4'],
      'min_images': 3,
      'max_files': 4,
      'max_bytes': 32,
    };
  }
}

void main() {
  test('A multi-GiB upload gets time to finish on a slow link', () {
    expect(uploadTimeout(1024), const Duration(minutes: 15));
    expect(
      uploadTimeout(4 * 1024 * 1024 * 1024),
      greaterThan(const Duration(hours: 2)),
    );
  });
  test('Remote credentials require HTTPS and an origin', () {
    expect(
      StudioApi.normalize('https://studio.example.org/'),
      'https://studio.example.org',
    );
    for (final unsafe in [
      'http://studio.example.org',
      'https://name@studio.example.org',
      'https://studio.example.org/path',
    ]) {
      expect(() => StudioApi.normalize(unsafe), throwsFormatException);
    }
  });
  test('Invalid selections stay editable before a draft is created', () async {
    final api = CaptureApi();
    addTearDown(api.client.close);
    await expectLater(
      api.checkedSizes([File('one.jpg'), File('two.jpg')]),
      throwsStateError,
    );
    await expectLater(
      api.checkedSizes([File('unsupported.heic')]),
      throwsStateError,
    );
  });
  testWidgets(
    'Compact navigation opens the offline library and connection dialog',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const Studio());
      await tester.pumpAndSettle();
      expect(find.byType(PillSelector<int>), findsOneWidget);
      expect(find.text('Dienst verbinden'), findsOneWidget);
      await tester.tap(find.text('Offline'));
      await tester.pumpAndSettle();
      expect(find.text('Noch keine Offline-Szenen'), findsOneWidget);
      await tester.tap(find.byTooltip('Rekonstruktionsdienst verbinden'));
      await tester.pumpAndSettle();
      expect(find.text('Client-Schlüssel'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Serveradresse'),
        'http://studio.example.org',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Verbinden'));
      await tester.pumpAndSettle();
      expect(find.textContaining('lokale Tests'), findsOneWidget);
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'Prompt dialog keeps its controller alive while closing as keyboard retracts',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          theme: studioTheme(Brightness.light),
          darkTheme: studioTheme(Brightness.dark),
          builder: (_, child) => BackdropGroup(child: child!),
          home: Theme(
            data: studioTheme(Brightness.dark),
            child: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostContext = ctx;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );

      // Submit via button while keyboard viewInsets change mid-exit animation.
      final calibrated = showPromptDialog(
        hostContext,
        title: 'Maßstab kalibrieren',
        body: 'Wie lang ist der letzte Abschnitt (aktuell 1.20 Einheiten) in Wirklichkeit?',
        action: 'Kalibrieren',
        label: 'Tatsächliche Länge',
        suffix: 'cm',
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '25.5');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Kalibrieren'));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump(const Duration(milliseconds: 50));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(await calibrated, '25.5');

      // Cancel while keyboard viewInsets change mid-exit animation.
      final renamed = showPromptDialog(
        hostContext,
        title: 'Szene umbenennen',
        action: 'Speichern',
        label: 'Szenenname',
        initial: 'Alter Name',
        maxLength: 80,
      );
      await tester.pumpAndSettle();
      expect(find.text('Alter Name'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Abbrechen'));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump(const Duration(milliseconds: 50));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(await renamed, isNull);

      // Submit via keyboard action while keyboard viewInsets retract.
      final noted = showPromptDialog(
        hostContext,
        title: 'Markierung hinzufügen',
        action: 'Markierung hinzufügen',
        label: 'Name',
        hint: 'Zum Beispiel: Griff',
        maxLength: 60,
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Griff');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pump(const Duration(milliseconds: 50));
      tester.view.viewInsets = FakeViewPadding.zero;
      await tester.pumpAndSettle();
      expect(await noted, 'Griff');
    },
  );
}

import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/features/repertoire/presentation/widgets/import_conflict_dialog.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final device = DateTime(2026, 3, 10, 12);

  ImportConflictRow row(
    int i, {
    DateTime? file,
    bool dated = true,
    List<String> extra = const [],
  }) => ImportConflictRow(
    title: 'Song $i with a rather long title that wraps',
    deviceDate: device,
    fileDate: file ?? device.toUtc().add(const Duration(hours: 1)),
    fileDated: dated,
    extraLines: extra,
  );

  ImportChoice? answer;
  var answers = 0;

  Future<void> open(
    WidgetTester tester, {
    required List<ImportConflictRow> rows,
    List<String> others = const [],
    int newCount = 0,
    Locale locale = const Locale('en'),
    ThemeData? theme,
    Size size = const Size(800, 1200),
    double textScale = 1,
  }) async {
    answers = 0;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        theme: theme,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              answer = await ImportConflictDialog.show(
                context,
                rows: rows,
                others: others,
                newCount: newCount,
              );
              answers++;
            },
            child: const Text('ask'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('ask'));
    await tester.pumpAndSettle();
  }

  testWidgets('shows both dates and marks only the later one', (tester) async {
    await open(
      tester,
      rows: [
        row(1),
        row(2, file: device.toUtc().subtract(const Duration(hours: 1))),
        row(3, dated: false),
      ],
      others: ['Theirs'],
    );

    expect(find.text('3 songs already exist'), findsOneWidget);
    expect(
      find.textContaining('On this device: Mar 10, 2026'),
      findsNWidgets(3),
    );
    expect(find.textContaining('In the file: Mar 10, 2026'), findsNWidgets(2));
    expect(find.text('In the file: no date'), findsOneWidget);
    expect(find.text('Newer'), findsNWidgets(2));
    final marks = tester.getTopLeft(find.text('Newer').first).dy;
    expect(
      marks,
      moreOrLessEquals(
        tester.getTopLeft(find.textContaining('In the file').first).dy,
        epsilon: 24,
      ),
    );
    expect(
      find.text("Belongs to someone else, won't be changed"),
      findsOneWidget,
    );
    expect(find.text('Theirs'), findsOneWidget);
    // Nothing new: no third button.
    expect(find.textContaining('Import only the new ones'), findsNothing);
  });

  testWidgets('each button gives its answer', (tester) async {
    for (final (label, expected) in [
      ('Cancel', null),
      ('Import only the new ones (2)', ImportChoice.onlyNew),
      ('Replace', ImportChoice.replace),
    ]) {
      await open(tester, rows: [row(1)], newCount: 2);
      expect(find.text('1 song already exists'), findsOneWidget);
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(answers, 1);
      expect(answer, expected);
    }
  });

  testWidgets('a row shows its extra lines', (tester) async {
    await open(
      tester,
      rows: [
        row(1, extra: ['Its notes will be set aside']),
      ],
      size: const Size(320, 640),
      textScale: 1.6,
    );

    expect(find.text('Its notes will be set aside'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final locale in ['en', 'es']) {
    for (final dark in [false, true]) {
      testWidgets('30 songs fit at 320 pt with 160% text, $locale, '
          '${dark ? 'dark' : 'light'}', (tester) async {
        await open(
          tester,
          rows: [
            for (var i = 0; i < 30; i++) row(i, extra: ['Extra line']),
          ],
          others: ['Theirs'],
          newCount: 30,
          locale: Locale(locale),
          theme: dark ? AppTheme.dark : AppTheme.light,
          size: const Size(320, 568),
          textScale: 1.6,
        );

        expect(tester.takeException(), isNull);
        final replace = find.text(locale == 'en' ? 'Replace' : 'Reemplazar');
        expect(replace.hitTestable(), findsOneWidget);
        // The last song is reached by scrolling.
        await tester.ensureVisible(find.text('Theirs'));
        await tester.pumpAndSettle();
        expect(find.text('Theirs').hitTestable(), findsOneWidget);
        for (final button in [
          find.byType(TextButton).last,
          find.byType(OutlinedButton),
          find.byType(FilledButton),
        ]) {
          expect(tester.getSize(button).height, greaterThanOrEqualTo(44));
        }
        await tester.tap(replace);
        await tester.pumpAndSettle();
        expect(answer, ImportChoice.replace);
        expect(tester.takeException(), isNull);
      });
    }
  }
}

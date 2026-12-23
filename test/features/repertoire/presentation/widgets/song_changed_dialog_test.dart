import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/features/repertoire/presentation/widgets/song_changed_dialog.dart';
import 'package:battuta/l10n/generated/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  /// Opens what [open] shows and keeps its answer in the returned list.
  Future<List<Object?>> show(
    WidgetTester tester,
    Future<Object?> Function(BuildContext context) open, {
    String locale = 'en',
    bool dark = false,
  }) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final answers = <Object?>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: dark ? AppTheme.dark : AppTheme.light,
        locale: Locale(locale),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.6)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => answers.add(await open(context)),
            child: const Text('go'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    return answers;
  }

  void expectTouchTarget(WidgetTester tester, Finder button) {
    final size = tester.getSize(button);
    expect(size.height, greaterThanOrEqualTo(44));
    expect(size.width, greaterThanOrEqualTo(44));
  }

  for (final locale in ['en', 'es']) {
    for (final dark in [false, true]) {
      final how = '$locale, ${dark ? 'dark' : 'light'}';
      final l10n = lookupAppLocalizations(Locale(locale));

      testWidgets('the question fits 320 pt at 160% text ($how)', (
        tester,
      ) async {
        await show(tester, askReplaceSong, locale: locale, dark: dark);

        expect(find.text(l10n.songChangedTitle), findsOneWidget);
        expectTouchTarget(tester, find.widgetWithText(TextButton, l10n.cancel));
        expectTouchTarget(
          tester,
          find.widgetWithText(FilledButton, l10n.songChangedReplace),
        );
      });

      testWidgets('a refusal has only Cancel and fits 320 pt ($how)', (
        tester,
      ) async {
        await show(
          tester,
          (context) => showSaveRefused(context, l10n.songSectionGoneTitle),
          locale: locale,
          dark: dark,
        );

        expect(find.text(l10n.songSectionGoneTitle), findsOneWidget);
        expect(find.byType(FilledButton), findsNothing);
        expectTouchTarget(tester, find.widgetWithText(TextButton, l10n.cancel));
      });
    }
  }

  testWidgets('dismissing the question is cancelling it', (tester) async {
    final answers = await show(tester, askReplaceSong);

    await tester.tapAt(const Offset(2, 2));
    await tester.pumpAndSettle();

    expect(answers, [false]);
  });
}

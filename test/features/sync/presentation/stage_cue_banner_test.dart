import 'package:battuta/app/theme/app_theme.dart';
import 'package:battuta/app/theme/battuta_brand.dart';
import 'package:battuta/features/sync/presentation/widgets/stage_cue_banner.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget buildTestWidget({
    required ThemeMode mode,
    required Widget child,
    Size size = const Size(800, 600),
  }) {
    return MaterialApp(
      themeMode: mode,
      theme: ThemeData(
        brightness: Brightness.light,
        scaffoldBackgroundColor: AppTheme.pearlBackground,
      ),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppTheme.obsidian,
      ),
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: Scaffold(
          body: Center(
            child: SizedBox(width: size.width, child: child),
          ),
        ),
      ),
    );
  }

  group('StageCueBanner', () {
    testWidgets('shows the director next label in Dark Mode', (tester) async {
      await tester.pumpWidget(
        buildTestWidget(
          mode: ThemeMode.dark,
          child: const StageCueBanner(label: 'Coro glorioso'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('CORO GLORIOSO'), findsOneWidget);
      expect(find.text('DIRECTOR NEXT'), findsOneWidget);

      final container = tester.widget<Container>(find.byType(Container).first);
      final decoration = container.decoration as BoxDecoration;
      expect(decoration.color, BattutaBrand.dark.card);
      expect(decoration.border?.top.color, AppTheme.amberAccent);
    });

    testWidgets('renders in Light Mode', (tester) async {
      await tester.pumpWidget(
        buildTestWidget(
          mode: ThemeMode.light,
          child: const StageCueBanner(label: 'Coro'),
        ),
      );
      await tester.pumpAndSettle();

      final container = tester.widget<Container>(find.byType(Container).first);
      final decoration = container.decoration as BoxDecoration;
      expect(decoration.color, BattutaBrand.light.card);
      expect(decoration.border?.top.color, AppTheme.amberAccent);
    });

    testWidgets('does not overflow at 320 pt with a long label', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildTestWidget(
          mode: ThemeMode.dark,
          size: const Size(320, 600),
          child: StageCueBanner(
            label: 'A very long song title that cannot possibly fit',
            onDismiss: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('stage_cue_dismiss_button')),
        findsOneWidget,
      );
    });

    testWidgets('dismiss is a 44 x 44 pt target', (tester) async {
      var dismissed = false;
      await tester.pumpWidget(
        buildTestWidget(
          mode: ThemeMode.dark,
          child: StageCueBanner(
            label: 'Coro',
            onDismiss: () => dismissed = true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dismiss = find.byKey(const ValueKey('stage_cue_dismiss_button'));
      final size = tester.getSize(dismiss);
      expect(size.width, greaterThanOrEqualTo(44.0));
      expect(size.height, greaterThanOrEqualTo(44.0));
      await tester.tap(dismiss);
      expect(dismissed, isTrue);
    });
  });
}

import 'dart:math' as math;

import 'package:battuta/features/live_session/presentation/widgets/performance_chart.dart';
import 'package:battuta/features/repertoire/presentation/widgets/chord_lyrics_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Lyric lines long enough to wrap, so that a change of width alone changes
/// the height of the sections.
String wrappingLyrics(String tag, int lines) => [
  for (var i = 0; i < lines; i++)
    '[E]$tag $i walking in the light of the morning we lift [A]our voices '
        'higher and higher than before',
].join('\n');

final _chart = find.byKey(const ValueKey('performance_chart_scroll'));

ScrollPosition chartPosition(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _chart, matching: find.byType(Scrollable)),
    )
    .position;

/// What the reading line crosses, read off the screen: the section and how far
/// through it (0 to 1).
(int, double) placeOnScreen(WidgetTester tester) {
  final view = tester.getRect(_chart);
  final line =
      view.top +
      math.min(
        view.height * PerformanceChart.readingLine,
        chartPosition(tester).pixels + 8,
      );
  final cards = find.byType(ChordSectionCard);
  final rects = [
    for (var i = 0; i < cards.evaluate().length; i++)
      tester.getRect(cards.at(i)),
  ];
  var current = 0;
  for (var i = 0; i < rects.length; i++) {
    if (rects[i].top <= line + 0.5) current = i;
  }
  final span = current + 1 < rects.length
      ? rects[current + 1].top - rects[current].top
      : rects[current].height;
  return (current, ((line - rects[current].top) / span).clamp(0.0, 1.0));
}

double sectionHeight(WidgetTester tester, int index) =>
    tester.getSize(find.byType(ChordSectionCard).at(index)).height;

/// The window takes a new size and the chart draws it. Frames take no time, so
/// a running auto-scroll does not move meanwhile.
Future<void> resizeTo(WidgetTester tester, double width, double height) async {
  tester.view.physicalSize = Size(width, height);
  await tester.pump();
  await tester.pump();
}

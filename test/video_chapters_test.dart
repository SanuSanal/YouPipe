import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/features/watch/chapter_sheet.dart';
import 'package:youpipe/innertube/models.dart';
import 'package:youpipe/innertube/parsers.dart';

void main() {
  test('creator chapters win, sort by start time, and ignore duplicate markers', () {
    Map<String, dynamic> marker(String title, String start) => {
      'chapterRenderer': {
        'title': {'simpleText': title},
        'timeRangeStartMillis': start,
      },
    };
    final chapters = parseWatchChapters({
      'playerOverlays': {
        'playerOverlayRenderer': {
          'decoratedPlayerBarRenderer': {
            'decoratedPlayerBarRenderer': {
              'playerBar': {
                'multiMarkersPlayerBarRenderer': {
                  'markersMap': [
                    {
                      'key': 'AUTO_CHAPTERS',
                      'value': {
                        'chapters': [marker('Automatic', '0')],
                      },
                    },
                    {
                      'key': 'DESCRIPTION_CHAPTERS',
                      'value': {
                        'chapters': [
                          marker('Neurons', '42000'),
                          marker('Introduction', '0'),
                          marker('Duplicate', '42000'),
                          marker('Invalid', '-1000'),
                        ],
                      },
                    },
                  ],
                },
              },
            },
          },
        },
      },
    });
    expect(chapters.map((chapter) => chapter.title), ['Introduction', 'Neurons']);
    expect(chapterAt(chapters, const Duration(seconds: 42))?.title, 'Neurons');
  });

  test('the chapters panel supplies titles and can use its time label', () {
    final chapters = parseWatchChapters({
      'engagementPanels': [
        {
          'engagementPanelSectionListRenderer': {
            'targetId': 'engagement-panel-macro-markers-auto-chapters',
            'content': {
              'macroMarkersListRenderer': {
                'contents': [
                  {
                    'macroMarkersListItemRenderer': {
                      'title': {'simpleText': 'Automatic introduction'},
                      'timeDescription': {'simpleText': '1:06'},
                    },
                  },
                ],
              },
            },
          },
        },
      ],
    });
    expect(chapters.single.start, const Duration(seconds: 66));
    expect(parseWatchChapters({'frameworkUpdates': {}}), isEmpty);
  });

  testWidgets('chapter list highlights the current chapter and returns the selected start', (tester) async {
    Chapter? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showChapterSheet(context, const [
                  Chapter('Introduction', Duration.zero, null),
                  Chapter('Neurons', Duration(seconds: 42), null),
                ], const Duration(seconds: 21));
              },
              child: const Text('Open chapters'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open chapters'));
    await tester.pumpAndSettle();
    final intro = tester.widgetList<Semantics>(
      find.ancestor(of: find.text('Introduction'), matching: find.byType(Semantics)),
    );
    expect(intro.any((row) => row.properties.selected == true), isTrue);
    await tester.tap(find.text('Neurons'));
    await tester.pumpAndSettle();
    expect(selected?.start, const Duration(seconds: 42));
  });
}

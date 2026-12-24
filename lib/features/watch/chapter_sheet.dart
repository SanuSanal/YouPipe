import 'package:flutter/material.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../innertube/models.dart';
import '../../ui/language.dart';
import '../../ui/theme/yt_theme.dart';
import '../../ui/widgets/common.dart';
import '../../util/format.dart';

Future<Chapter?> showChapterSheet(
  BuildContext context,
  List<Chapter> chapters,
  Duration position, {
  String? fallbackThumbnail,
}) => showModalBottomSheet<Chapter>(
  context: context,
  useRootNavigator: true,
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  constraints: const BoxConstraints(maxWidth: 640),
  builder: (sheet) => FractionallySizedBox(
    heightFactor: 0.75,
    child: SafeArea(
      top: false,
      child: ChapterPanel(
        chapters: chapters,
        position: position,
        fallbackThumbnail: fallbackThumbnail,
        onClose: () => Navigator.pop(sheet),
        onSelected: (chapter) => Navigator.pop(sheet, chapter),
      ),
    ),
  ),
);

class ChapterPanel extends StatelessWidget {
  const ChapterPanel({
    super.key,
    required this.chapters,
    required this.position,
    required this.onClose,
    required this.onSelected,
    this.fallbackThumbnail,
  });

  final List<Chapter> chapters;
  final Duration position;
  final VoidCallback onClose;
  final ValueChanged<Chapter> onSelected;
  final String? fallbackThumbnail;

  @override
  Widget build(BuildContext context) {
    final colors = context.yt;
    final current = chapterAt(chapters, position);
    return Material(
      color: colors.raised,
      child: FocusTraversalGroup(
        child: Column(
          children: [
            ListTile(
              title: Text(context.vv('Chapters'), style: Theme.of(context).textTheme.titleLarge),
              trailing: IconButton(tooltip: context.vv('Close'), icon: const Icon(Symbols.close), onPressed: onClose),
            ),
            Divider(height: 1, color: colors.divider),
            Expanded(
              child: LayoutBuilder(
                builder: (context, bounds) {
                  final thumbnailWidth = (bounds.maxWidth * 0.36).clamp(76.0, 132.0);
                  return ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    itemCount: chapters.length,
                    itemBuilder: (context, index) {
                      final chapter = chapters[index];
                      final selected = chapter == current;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Semantics(
                          selected: selected,
                          button: true,
                          child: Material(
                            color: selected ? colors.chip : Colors.transparent,
                            borderRadius: BorderRadius.circular(12),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              autofocus: selected,
                              onTap: () => onSelected(chapter),
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: Row(
                                  children: [
                                    YtImage(
                                      chapter.thumbnail ?? fallbackThumbnail,
                                      width: thumbnailWidth,
                                      height: thumbnailWidth * 9 / 16,
                                      radius: 8,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            chapter.title,
                                            maxLines: 3,
                                            overflow: TextOverflow.ellipsis,
                                            style: YtText.rowTitle,
                                          ),
                                          const SizedBox(height: 5),
                                          DecoratedBox(
                                            decoration: BoxDecoration(
                                              color: colors.link.withValues(alpha: 0.13),
                                              borderRadius: BorderRadius.circular(5),
                                            ),
                                            child: Padding(
                                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                              child: Text(
                                                formatDuration(chapter.start),
                                                style: TextStyle(
                                                  color: colors.link,
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    if (selected)
                                      Padding(
                                        padding: const EdgeInsetsDirectional.only(start: 6),
                                        child: Icon(Symbols.play_arrow, color: colors.link, size: 18),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

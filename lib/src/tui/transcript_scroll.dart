import 'package:nocterm/nocterm.dart';

/// Scrolls the transcript, and knows where each block starts.
class TranscriptScroll extends AutoScrollController {
  RenderListViewport? _list;

  @override
  void attach(Object renderObject) {
    super.attach(renderObject);
    if (renderObject is RenderListViewport) _list = renderObject;
  }

  @override
  void detach(Object renderObject) {
    super.detach(renderObject);
    if (_list == renderObject) _list = null;
  }

  /// Puts the nearest of [blocks] above the top of the view ([step] -1), or under it (1), at the top. Without one,
  /// the view stays.
  void toBlock(int step, Iterable<int> blocks) {
    final tops = [for (final block in blocks) ?_list?.getItemOffsetAndExtent(block)?.$1];
    final next = step < 0 ? tops.where((y) => y < offset).lastOrNull : tops.where((y) => y > offset).firstOrNull;
    if (next != null) jumpTo(next);
  }
}

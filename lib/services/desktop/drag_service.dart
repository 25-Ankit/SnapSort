// Windows drag-out adapter.
//
// Wraps a screenshot tile/viewer image so dragging it into WhatsApp Desktop,
// Discord, VS Code, Notion, Chrome or Explorer provides both the real file URI
// and PNG bytes. Android builds return the child untouched.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

class ScreenshotDragWrapper extends StatelessWidget {
  const ScreenshotDragWrapper({
    super.key,
    required this.assetId,
    required this.filePath,
    required this.loadBytes,
    required this.child,
  });

  final String assetId;
  final String? filePath;
  final Future<Uint8List?> Function() loadBytes;
  final Widget child;

  static bool get isSupported => !kIsWeb && Platform.isWindows;

  @override
  Widget build(BuildContext context) {
    if (!isSupported) return child;

    return DragItemWidget(
      dragItemProvider: (request) async {
        final item = DragItem(
          suggestedName: _suggestedName(),
          localData: assetId,
        );

        final path = filePath?.trim();
        if (path != null && path.isNotEmpty && File(path).existsSync()) {
          item.add(Formats.fileUri(Uri.file(path)));
        }

        final bytes = await loadBytes();
        if (bytes != null && bytes.isNotEmpty) {
          item.add(Formats.png(bytes));
        }
        return item;
      },
      allowedOperations: () => const [DropOperation.copy],
      child: DraggableWidget(child: child),
    );
  }

  String _suggestedName() {
    final path = filePath?.trim();
    if (path != null && path.isNotEmpty) {
      final name = path.split(RegExp(r'[\\/]')).last;
      if (name.isNotEmpty) return name;
    }
    return 'snapsort_$assetId.png';
  }
}

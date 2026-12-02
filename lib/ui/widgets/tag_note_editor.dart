// Inline #tag chips + 1-line note editor for ViewerScreen details sheet.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/state/screenshot_provider.dart';

class TagNoteEditor extends StatefulWidget {
  const TagNoteEditor({
    super.key,
    required this.item,
  });

  final dynamic item; // ScreenshotItem

  @override
  State<TagNoteEditor> createState() => _TagNoteEditorState();
}

class _TagNoteEditorState extends State<TagNoteEditor> {
  late List<String> _tags;
  late TextEditingController _noteController;
  bool _isEditingTags = false;
  final _tagInputController = TextEditingController();
  final FocusNode _tagFocusNode = FocusNode();
  bool _hasChanges = false;

  @override
  void initState() {
    super.initState();
    _tags = List.from(widget.item.tags);
    _noteController = TextEditingController(text: widget.item.note);
    _noteController.addListener(_onNoteChanged);
  }

  @override
  void didUpdateWidget(covariant TagNoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.assetId != widget.item.assetId) {
      _tags = List.from(widget.item.tags);
      _noteController.text = widget.item.note;
      _hasChanges = false;
      setState(() {});
    }
  }

  void _onNoteChanged() {
    if (!_hasChanges) {
      _hasChanges = true;
      setState(() {});
    }
  }

  @override
  void dispose() {
    _noteController.removeListener(_onNoteChanged);
    _noteController.dispose();
    _tagInputController.dispose();
    _tagFocusNode.dispose();
    super.dispose();
  }

  void _addTag(String tag) {
    final normalized = tag.trim().toLowerCase();
    if (normalized.isEmpty) return;
    if (!_tags.contains(normalized)) {
      setState(() {
        _tags = [..._tags, normalized];
        _hasChanges = true;
      });
    }
    _tagInputController.clear();
  }

  void _removeTag(String tag) {
    setState(() {
      _tags = _tags.where((t) => t != tag).toList();
      _hasChanges = true;
    });
  }

  void _save() {
    final provider = context.read<ScreenshotProvider>();
    provider.updateTagsAndNote(
      widget.item.assetId,
      _tags,
      _noteController.text.trim(),
    );
    setState(() {
      _hasChanges = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Tags section
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tags',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  ..._tags.map((tag) => _TagChip(
                    label: tag,
                    onDelete: () => _removeTag(tag),
                  )),
                  if (!_isEditingTags)
                    ActionChip(
                      avatar: Icon(Icons.add, size: 16, color: colorScheme.primary),
                      label: Text('Add', style: TextStyle(color: colorScheme.primary)),
                      onPressed: () => setState(() => _isEditingTags = true),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (_isEditingTags)
                    SizedBox(
                      width: 120,
                      child: TextField(
                        controller: _tagInputController,
                        focusNode: _tagFocusNode,
                        decoration: InputDecoration(
                          hintText: '#tag',
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(20),
                          ),
                        ),
                        onSubmitted: (value) {
                          _addTag(value);
                          _tagFocusNode.requestFocus();
                        },
                        onEditingComplete: () {
                          if (_tagInputController.text.isEmpty) {
                            setState(() => _isEditingTags = false);
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        
        const SizedBox(height: 16),
        
        // Note section
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Note',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: TextField(
                controller: _noteController,
                maxLines: 1,
                decoration: InputDecoration(
                  hintText: 'Add a note...',
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  suffixIcon: _hasChanges
                      ? IconButton(
                          icon: Icon(Icons.save, color: colorScheme.primary, size: 20),
                          onPressed: _save,
                          tooltip: 'Save',
                        )
                      : null,
                ),
                onSubmitted: (_) => _save(),
              ),
            ),
          ],
        ),
        
        if (_hasChanges)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.save, size: 16),
                  label: const Text('Save Changes'),
                  onPressed: _save,
                ),
                const SizedBox(width: 8),
                TextButton(
                  child: const Text('Discard'),
                  onPressed: () {
                    _noteController.text = widget.item.note;
                    _tags = List.from(widget.item.tags);
                    _hasChanges = false;
                    setState(() {});
                  },
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({required this.label, required this.onDelete});
  final String label;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return InputChip(
      label: Text('#$label'),
      onDeleted: onDelete,
      deleteIcon: const Icon(Icons.close, size: 16),
      visualDensity: VisualDensity.compact,
      backgroundColor: colorScheme.surfaceContainerHighest,
      labelStyle: TextStyle(
        color: colorScheme.onSurfaceVariant,
        fontSize: 12,
      ),
    );
  }
}

/// Compact badge showing smart category and source app
class CategoryAppBadge extends StatelessWidget {
  const CategoryAppBadge({
    super.key,
    required this.smartCategory,
    required this.sourceApp,
  });

  final String smartCategory;
  final String sourceApp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (smartCategory != 'General') ...[
          _Badge(
            label: _shortCategory(smartCategory),
            color: _categoryColor(smartCategory, colorScheme),
          ),
          const SizedBox(width: 4),
        ],
        _Badge(
          label: sourceApp,
          color: colorScheme.surfaceContainerHighest,
          textColor: colorScheme.onSurfaceVariant,
        ),
      ],
    );
  }
  
  String _shortCategory(String cat) {
    switch (cat) {
      case 'Receipts': return '🧾';
      case 'Code & Links': return '💻';
      case 'OTPs & Codes': return '🔐';
      default: return '';
    }
  }
  
  Color _categoryColor(String cat, ColorScheme scheme) {
    switch (cat) {
      case 'Receipts': return Colors.green.withOpacity(0.2);
      case 'Code & Links': return Colors.blue.withOpacity(0.2);
      case 'OTPs & Codes': return Colors.orange.withOpacity(0.2);
      default: return scheme.surfaceContainerHighest;
    }
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    required this.color,
    this.textColor,
  });
  final String label;
  final Color color;
  final Color? textColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: textColor ?? Theme.of(context).colorScheme.onSurface,
          fontWeight: FontWeight.w500,
          fontSize: 11,
        ),
      ),
    );
  }
}
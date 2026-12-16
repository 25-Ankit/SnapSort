// Inline #tag chips + 1-line note editor for ViewerScreen details sheet.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/data/models/screenshot_item.dart';
import 'package:snap_index/services/voice/voice_input_service.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';

class TagNoteEditor extends StatefulWidget {
  const TagNoteEditor({
    super.key,
    required this.item,
    this.voiceInputService,
  });

  final ScreenshotItem item;

  /// Injectable so note dictation can be tested without the speech plugin.
  final VoiceInputService? voiceInputService;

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
  bool _saving = false;
  late final VoiceInputService _voice;
  bool _voiceListening = false;
  String _noteVoicePrefix = '';

  @override
  void initState() {
    super.initState();
    _tags = List.from(widget.item.tags);
    _noteController = TextEditingController(text: widget.item.note);
    _noteController.addListener(_onNoteChanged);
    _voice = widget.voiceInputService ?? VoiceInputService.instance;
  }

  @override
  void didUpdateWidget(covariant TagNoteEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.assetId != widget.item.assetId) {
      // Keep the editor in lock-step with PageView page changes. Mutating
      // directly here is safe because didUpdateWidget is followed by build().
      _tags = List.from(widget.item.tags);
      _noteController.text = widget.item.note;
      _noteController.selection = TextSelection.collapsed(
        offset: _noteController.text.length,
      );
      _tagInputController.clear();
      _isEditingTags = false;
      _hasChanges = false;
      _saving = false;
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
    unawaited(_voice.cancel());
    _noteController.removeListener(_onNoteChanged);
    _noteController.dispose();
    _tagInputController.dispose();
    _tagFocusNode.dispose();
    super.dispose();
  }

  String? _voiceLocale() {
    try {
      return context.read<SettingsProvider>().voiceLocaleId;
    } catch (_) {
      return null;
    }
  }

  Future<void> _toggleVoiceNote() async {
    if (!_voice.isSupported) return;
    if (_voiceListening || _voice.isListening) {
      await _voice.stopListening();
      if (mounted) setState(() => _voiceListening = false);
      return;
    }

    _noteVoicePrefix = _noteController.text;
    final result = await _voice.startListening(
      localeId: _voiceLocale(),
      mode: VoiceInputMode.dictation,
      onResult: (text, isFinal) {
        if (!mounted || text.trim().isEmpty) return;
        final prefix = _noteVoicePrefix;
        final joiner =
            prefix.isEmpty || prefix.endsWith(' ') || prefix.endsWith('\n')
                ? ''
                : ' ';
        final next = '$prefix$joiner$text';
        _noteController.text = next;
        _noteController.selection =
            TextSelection.collapsed(offset: next.length);
        setState(() {
          _hasChanges = true;
          if (isFinal) _voiceListening = false;
        });
      },
      onError: (message) {
        if (!mounted) return;
        setState(() => _voiceListening = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      },
      onDone: () {
        if (mounted) setState(() => _voiceListening = false);
      },
    );

    if (!mounted) return;
    if (!result.started) {
      setState(() => _voiceListening = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(result.message ?? 'Voice input is unavailable.'),
        ),
      );
      return;
    }
    setState(() => _voiceListening = true);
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

  Future<void> _save() async {
    if (_saving) return;
    final provider = context.read<ScreenshotProvider>();
    final note = _noteController.text.trim();
    setState(() => _saving = true);
    await provider.updateTagsAndNote(
      widget.item.assetId,
      _tags,
      note,
    );
    if (!mounted) return;
    setState(() {
      _saving = false;
      _noteController.text = note;
      _noteController.selection = TextSelection.collapsed(
        offset: _noteController.text.length,
      );
      _hasChanges = false;
    });
    if (provider.errorMessage != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(provider.errorMessage!)),
      );
    }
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
                      avatar:
                          Icon(Icons.add, size: 16, color: colorScheme.primary),
                      label: Text('Add',
                          style: TextStyle(color: colorScheme.primary)),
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
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 8),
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
                key: const Key('tag-note-field'),
                controller: _noteController,
                minLines: 1,
                maxLines: 3,
                keyboardType: TextInputType.multiline,
                textInputAction: TextInputAction.newline,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  hintText: 'Add a note...',
                  isDense: true,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                  suffixIcon: _hasChanges
                      ? IconButton(
                          icon: _saving
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : Icon(
                                  Icons.save,
                                  color: colorScheme.primary,
                                  size: 20,
                                ),
                          onPressed: _saving ? null : _save,
                          tooltip: 'Save',
                        )
                      : null,
                ),
              ),
            ),
            if (_voice.isSupported)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: IconButton(
                  key: const Key('note-voice-button'),
                  tooltip: _voiceListening ? 'Stop dictation' : 'Dictate note',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    _voiceListening ? Icons.mic : Icons.mic_none,
                    size: 20,
                    color: _voiceListening ? colorScheme.primary : null,
                  ),
                  onPressed: _toggleVoiceNote,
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
                  key: const Key('save-note'),
                  icon: const Icon(Icons.save, size: 16),
                  label: const Text('Save Changes'),
                  onPressed: _saving ? null : _save,
                ),
                const SizedBox(width: 8),
                TextButton(
                  child: const Text('Discard'),
                  onPressed: () {
                    _noteController.text = widget.item.note;
                    _noteController.selection = TextSelection.collapsed(
                      offset: _noteController.text.length,
                    );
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
            textColor: _categoryTextColor(smartCategory, colorScheme),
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
      case 'Receipts':
        return '🧾';
      case 'Code & Links':
        return '💻';
      case 'OTPs & Codes':
        return '🔐';
      default:
        return '';
    }
  }

  Color _categoryColor(String cat, ColorScheme scheme) {
    switch (cat) {
      case 'Receipts':
        return scheme.tertiaryContainer;
      case 'Code & Links':
        return scheme.secondaryContainer;
      case 'OTPs & Codes':
        return scheme.primaryContainer;
      default:
        return scheme.surfaceContainerHighest;
    }
  }

  Color _categoryTextColor(String cat, ColorScheme scheme) {
    switch (cat) {
      case 'Receipts':
        return scheme.onTertiaryContainer;
      case 'Code & Links':
        return scheme.onSecondaryContainer;
      case 'OTPs & Codes':
        return scheme.onPrimaryContainer;
      default:
        return scheme.onSurface;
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

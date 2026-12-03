// Persistent list of extra Windows screenshot folders.
//
// The default Pictures\Screenshots folder always stays watched; this service
// only stores the user-added folders so they survive restarts. A plain JSON
// file under %APPDATA%\SnapSort keeps the implementation dependency-free.

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class WatchedFoldersService {
  WatchedFoldersService({
    Directory? storageDirectory,
    String fileName = 'watched_folders.json',
  })  : _storageDirectory = storageDirectory ?? _defaultStorageDirectory(),
        _fileName = fileName;

  final Directory _storageDirectory;
  final String _fileName;

  static Directory _defaultStorageDirectory() {
    final base = Platform.environment['APPDATA'] ??
        Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['HOME'] ??
        Directory.systemTemp.path;
    return Directory(p.join(base, 'SnapSort'));
  }

  File get file => File(p.join(_storageDirectory.path, _fileName));

  Future<List<String>> load() async {
    try {
      final handle = file;
      if (!await handle.exists()) return <String>[];
      final decoded = jsonDecode(await handle.readAsString());
      if (decoded is! List) return <String>[];
      final seen = <String>{};
      final folders = <String>[];
      for (final raw in decoded) {
        final value = raw.toString().trim();
        if (value.isEmpty) continue;
        final normalized = p.normalize(value);
        if (seen.add(normalized)) folders.add(normalized);
      }
      return folders;
    } catch (_) {
      // Corrupt/unreadable config is treated as an empty list, never fatal.
      return <String>[];
    }
  }

  Future<List<String>> add(String folder) async {
    final value = folder.trim();
    final folders = await load();
    if (value.isEmpty) return folders;
    final normalized = p.normalize(value);
    if (!folders.contains(normalized)) folders.add(normalized);
    await _save(folders);
    return folders;
  }

  Future<List<String>> remove(String folder) async {
    final normalized = p.normalize(folder.trim());
    final folders = await load();
    folders.removeWhere((value) => value == normalized);
    await _save(folders);
    return folders;
  }

  Future<void> _save(List<String> folders) async {
    if (!await _storageDirectory.exists()) {
      await _storageDirectory.create(recursive: true);
    }
    await file.writeAsString(jsonEncode(folders), flush: true);
  }
}

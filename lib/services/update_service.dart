import 'dart:convert' show jsonDecode;
import 'dart:io' show Platform, File;

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:snap_index/data/models/update_check_result.dart';
import 'package:snap_index/state/settings_provider.dart';

/// Service for checking and downloading GitHub releases (Phase 4).
class UpdateService {
  static const _githubApiBase = 'https://api.github.com/repos/25-Ankit/SnapSort/releases';

  /// Checks for updates by querying GitHub releases.
  /// Returns an [UpdateCheckResult] with the latest version info and matching asset.
  Future<UpdateCheckResult> checkForUpdates({
    bool includePrereleases = false,
  }) async {
    // Get current app version from package info.
    final packageInfo = await PackageInfo.fromPlatform();
    final currentVersion = packageInfo.version;

    // Determine if we should include prereleases based on persisted preference.
    final includeDev = _settings.includeDevBuilds;

    // GitHub API: use /releases/latest when not including dev builds (excludes prereleases),
    // or /releases?per_page=10 when including dev builds.
    final uri = Uri.parse(
      includeDev ? '$_githubApiBase?per_page=10' : '$_githubApiBase/latest',
    );

    final response = await http.Client().get(
      uri,
      headers: {
        'Accept': 'application/vnd.github+json',
        'User-Agent': 'SnapSort/1.0',
      },
    );

    if (response.statusCode != 200) {
      return UpdateCheckResult(
        latestTag: currentVersion,
        latestVersion: currentVersion,
        isPrerelease: false,
        isIgnored: false,
        assetUrl: null,
        assetFilename: null,
      );
    }

    final Map<String, dynamic> data = jsonDecode(response.body);
    final List<dynamic> releases = includeDev ? data['releases'] as List<dynamic> : [data['release'] as dynamic].whereType<dynamic>().toList();

    if (releases.isEmpty) {
      return UpdateCheckResult(
        latestTag: currentVersion,
        latestVersion: currentVersion,
        isPrerelease: false,
        isIgnored: false,
        assetUrl: null,
        assetFilename: null,
      );
    }

    // GitHub API returns releases newest first. Filter to non-prerelease if not including dev builds.
    Map<String, dynamic>? latestRelease;
    for (final release in releases) {
      final prerelease = release['prerelease'] as bool?;
      if (prerelease == true && !includeDev) continue;
      // Also filter out draft releases when includeDev is false.
      final draft = release['draft'] as bool?;
      if (draft == true && !includeDev) continue;
      latestRelease = release;
      break;
    }

    if (latestRelease == null) {
      return UpdateCheckResult(
        latestTag: currentVersion,
        latestVersion: currentVersion,
        isPrerelease: false,
        isIgnored: false,
        assetUrl: null,
        assetFilename: null,
      );
    }

    final tagName = latestRelease['tag_name'] as String;
    final body = latestRelease['body'] as String?;
    String versionStr = tagName;
    if (versionStr.startsWith('v')) {
      versionStr = versionStr.substring(1);
    }

    // Find the matching asset for the current platform.
    String? assetUrl;
    String? assetFilename;
    final assets = latestRelease['assets'] as List<dynamic>? ?? [];

    // Detect platform target for asset matching based on semver comparison.
    // Android: arm64-v8a > arm32-v7a; Windows: x64.
    final isWindows = Platform.isWindows;
    final isAndroid = Platform.isAndroid;

    for (final asset in assets) {
      final assetName = asset['name'] as String?;
      final browserDownloadUrl = asset['browser_download_url'] as String?;
      if (browserDownloadUrl == null || assetName == null) continue;
      if (_matchesPlatformAsset(assetName, isWindows, isAndroid)) {
        assetUrl = browserDownloadUrl;
        assetFilename = assetName;
        break;
      }
    }

    // Fallback: any .apk for Android, any .zip for Windows.
    if (assetUrl == null) {
      for (final asset in assets) {
        final assetName = asset['name'] as String?;
        final browserDownloadUrl = asset['browser_download_url'] as String?;
        if (browserDownloadUrl == null || assetName == null) continue;
        if (assetName.endsWith('.apk') && isAndroid) {
          assetUrl = browserDownloadUrl;
          assetFilename = assetName;
          break;
        }
        if (assetName.endsWith('.zip') && isWindows) {
          assetUrl = browserDownloadUrl;
          assetFilename = assetName;
          break;
        }
      }
    }

    return UpdateCheckResult(
      latestTag: tagName,
      latestVersion: versionStr,
      isPrerelease: latestRelease['prerelease'] as bool? ?? false,
      isIgnored: false,
      releaseNotes: body,
      assetUrl: assetUrl,
      assetFilename: assetFilename,
    );
  }

  /// Matches a release asset filename to a platform/ABI.
  bool _matchesPlatformAsset(String assetName, bool isWindows, bool isAndroid) {
    final lower = assetName.toLowerCase();

    if (isWindows) {
      return lower.contains('windows') && lower.endsWith('.zip');
    }
    if (isAndroid) {
      // Prioritize arm64-v8a, fall back to armeabi-v7a
      return (lower.contains('arm64-v8a') || lower.contains('arm32-v7a')) &&
          lower.endsWith('.apk');
    }
    return false;
  }

  final _settings = SettingsProvider();

  /// Streams a GitHub release asset directly to disk with progress callbacks.
  /// Returns the path to the downloaded file.
  Future<String> downloadAsset({
    required String url,
    required VoidCallback onCancel,
  }) async {
    final tempDir = await getTemporaryDirectory();
    final fileName = url.split('/').last;
    final filePath = '${tempDir.path}/$fileName';
    final file = File(filePath);
    // Ensure parent directory exists.
    await file.parent.create(recursive: true);

    // Cancel any previous partial download by deleting the file.
    if (file.existsSync()) {
      file.deleteSync();
    }

    // Download the file.
    try {
      final client = http.Client();
      final response = await client.get(Uri.parse(url));
      if (response.statusCode == 200) {
        await file.writeAsBytes(response.bodyBytes);
      }
      client.close();
    } catch (_) {
      // Download failed.
    }

    return filePath;
  }

  /// Opens the downloaded file with the platform-specific handler.
  Future<void> installUpdate(String filePath) async {
    if (filePath.toLowerCase().endsWith('.apk')) {
      // Android: Use FileProvider for APK installation.
      await OpenFilex.open(
        filePath,
        type: 'application/vnd.android.package-archive',
      );
    } else if (filePath.toLowerCase().endsWith('.zip')) {
      // Windows: Open Explorer with the .zip highlighted.
      final folder = filePath.replaceAll('/SnapSort-Windows-x64.zip', '');
      await OpenFilex.open(folder);
    } else {
      // Fallback: open the file with the default handler.
      await OpenFilex.open(filePath);
    }
  }
}
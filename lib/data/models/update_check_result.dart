// Phase 4: GitHub release check result.
class UpdateCheckResult {
  /// The latest available version tag (e.g. 'v1.1.0' or '1.1.0').
  final String latestTag;

  /// The latest version string.
  final String latestVersion;

  /// Whether the latest version is a prerelease/beta.
  final bool isPrerelease;

  /// Whether the user has chosen to ignore this tag.
  final bool isIgnored;

  /// The release notes body (Markdown).
  final String? releaseNotes;

  /// The asset download URL for the current platform/ABI, or null if no matching asset.
  final String? assetUrl;

  /// The asset filename (e.g. 'SnapSort-Android-11-to-16-arm64.apk').
  final String? assetFilename;

  UpdateCheckResult({
    required this.latestTag,
    required this.latestVersion,
    required this.isPrerelease,
    this.isIgnored = false,
    this.releaseNotes,
    this.assetUrl,
    this.assetFilename,
  });
}
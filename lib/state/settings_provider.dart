// Persisted, app-wide user preferences.
//
// The provider owns every setting shown on the Settings screen. Values are
// written through `shared_preferences`, which is supported on Android and
// Windows and is replaced by an in-memory store inside widget tests.

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:snap_index/core/platform_utils.dart';
import 'package:snap_index/core/theme.dart';

class SettingsProvider extends ChangeNotifier {
  SettingsProvider({SharedPreferences? preferences})
      : _preferences = preferences;

  static const String _themeModeKey = 'snapsort.theme_mode';
  static const String _themeColorPrefKey = 'snapsort.theme_color';
  static const String _amoledDarkKey = 'snapsort.amoled_dark';
  static const String _gridColumnsKey = 'snapsort.grid_columns';
  static const String _pinchKey = 'snapsort.pinch_to_zoom';
  static const String _swipeKey = 'snapsort.swipe_drawer';
  static const String _autoIndexKey = 'snapsort.auto_index';
  static const String _deviceNameKey = 'snapsort.custom_device_name';
  static const String _duplicatePromptKey = 'snapsort.duplicate_save_prompt';
  static const String _voiceLocaleKey = 'snapsort.voice_locale';
  static const String _includeDevBuildsKey = 'snapsort.include_dev_builds';
  static const String _autoFlagOtpKey = 'snapsort.auto_flag_otp';

  SharedPreferences? _preferences;
  bool _loaded = false;

  ThemeMode _themeMode = ThemeMode.system;
  String _themeColorKey = AppTheme.defaultThemeColorKey;
  bool _amoledDark = false;
  int _defaultGridColumns = 2;
  bool _pinchToZoomEnabled = true;
  bool _swipeDrawerEnabled = true;
  bool _autoIndexNewScreenshots = true;
  String _customDeviceName = '';
  bool _duplicateSavePrompt = true;
  String? _voiceLocaleId;
  bool _includeDevBuilds = false;
  bool _autoFlagOtp = false;

  bool get isLoaded => _loaded;
  ThemeMode get themeMode => _themeMode;
  String get themeColorKey => _themeColorKey;
  ThemeAccent get themeAccent => AppTheme.accentForKey(_themeColorKey);
  bool get amoledDark => _amoledDark;
  int get defaultGridColumns => _defaultGridColumns;
  bool get pinchToZoomEnabled => _pinchToZoomEnabled;
  bool get swipeDrawerEnabled => _swipeDrawerEnabled;
  bool get autoIndexNewScreenshots => _autoIndexNewScreenshots;
  String get customDeviceName => _customDeviceName;
  bool get duplicateSavePrompt => _duplicateSavePrompt;
  bool get includeDevBuilds => _includeDevBuilds;

  /// Null means "use the device / system speech locale".
  String? get voiceLocaleId => _voiceLocaleId;

  /// When enabled, screenshots matching OTP/verification-code patterns during
  /// OCR indexing are automatically flagged as temporary (expires in 24h).
  bool get autoFlagOtp => _autoFlagOtp;

  /// Name advertised in /ping, QR payloads, and the Host Mode header.
  ///
  /// A custom value always wins. Otherwise the existing platform fallback is
  /// preserved ("Android Device" / "Windows PC").
  String deviceNameFor(String platform) {
    final custom = _customDeviceName.trim();
    if (custom.isNotEmpty) return custom;
    return PlatformUtils.fallbackDeviceName(platform);
  }

  String get deviceName => deviceNameFor(PlatformUtils.platformName);

  Future<SharedPreferences> _prefs() async {
    _preferences ??= await SharedPreferences.getInstance();
    return _preferences!;
  }

  /// Loads persisted values. Safe to call more than once.
  Future<void> load() async {
    if (_loaded) return;
    final prefs = await _prefs();

    _themeMode = _decodeThemeMode(prefs.getString(_themeModeKey));
    final storedAccent = prefs.getString(_themeColorPrefKey);
    _themeColorKey = AppTheme.isKnownAccentKey(storedAccent)
        ? storedAccent!
        : AppTheme.defaultThemeColorKey;
    _amoledDark = prefs.getBool(_amoledDarkKey) ?? false;
    _defaultGridColumns =
        (prefs.getInt(_gridColumnsKey) ?? 2).clamp(2, 5).toInt();
    _pinchToZoomEnabled = prefs.getBool(_pinchKey) ?? true;
    _swipeDrawerEnabled = prefs.getBool(_swipeKey) ?? true;
    _autoIndexNewScreenshots = prefs.getBool(_autoIndexKey) ?? true;
    _customDeviceName = (prefs.getString(_deviceNameKey) ?? '').trim();
    _duplicateSavePrompt = prefs.getBool(_duplicatePromptKey) ?? true;
    _includeDevBuilds = prefs.getBool(_includeDevBuildsKey) ?? false;
    _autoFlagOtp = prefs.getBool(_autoFlagOtpKey) ?? false;
    final locale = prefs.getString(_voiceLocaleKey);
    _voiceLocaleId = (locale == null || locale.trim().isEmpty) ? null : locale;

    _loaded = true;
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setString(_themeModeKey, mode.name);
  }

  Future<void> setThemeColorKey(String key) async {
    final next = AppTheme.accentForKey(key).key;
    if (_themeColorKey == next) return;
    _themeColorKey = next;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setString(_themeColorPrefKey, next);
  }

  Future<void> setAmoledDark(bool enabled) async {
    if (_amoledDark == enabled) return;
    _amoledDark = enabled;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setBool(_amoledDarkKey, enabled);
  }

  Future<void> setDefaultGridColumns(int columns) async {
    final next = columns.clamp(2, 5).toInt();
    if (_defaultGridColumns == next) return;
    _defaultGridColumns = next;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setInt(_gridColumnsKey, next);
  }

  Future<void> setPinchToZoomEnabled(bool enabled) async {
    if (_pinchToZoomEnabled == enabled) return;
    _pinchToZoomEnabled = enabled;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setBool(_pinchKey, enabled);
  }

  Future<void> setSwipeDrawerEnabled(bool enabled) async {
    if (_swipeDrawerEnabled == enabled) return;
    _swipeDrawerEnabled = enabled;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setBool(_swipeKey, enabled);
  }

  Future<void> setAutoIndexNewScreenshots(bool enabled) async {
    if (_autoIndexNewScreenshots == enabled) return;
    _autoIndexNewScreenshots = enabled;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setBool(_autoIndexKey, enabled);
  }

  Future<void> setCustomDeviceName(String name) async {
    final next = name.trim();
    if (_customDeviceName == next) return;
    _customDeviceName = next;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setString(_deviceNameKey, next);
  }

  Future<void> setDuplicateSavePrompt(bool enabled) async {
    if (_duplicateSavePrompt == enabled) return;
    _duplicateSavePrompt = enabled;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setBool(_duplicatePromptKey, enabled);
  }

  Future<void> setVoiceLocaleId(String? localeId) async {
    final next =
        (localeId == null || localeId.trim().isEmpty) ? null : localeId.trim();
    if (_voiceLocaleId == next) return;
    _voiceLocaleId = next;
    notifyListeners();
    final prefs = await _prefs();
    if (next == null) {
      await prefs.remove(_voiceLocaleKey);
    } else {
      await prefs.setString(_voiceLocaleKey, next);
    }
  }

  Future<void> setIncludeDevBuilds(bool enabled) async {
    _includeDevBuilds = enabled;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setBool(_includeDevBuildsKey, enabled);
  }

  Future<void> setAutoFlagOtp(bool enabled) async {
    if (_autoFlagOtp == enabled) return;
    _autoFlagOtp = enabled;
    notifyListeners();
    final prefs = await _prefs();
    await prefs.setBool(_autoFlagOtpKey, enabled);
  }

  static ThemeMode _decodeThemeMode(String? value) {
    switch (value) {
      case 'light':
        return ThemeMode.light;
      case 'dark':
        return ThemeMode.dark;
      default:
        return ThemeMode.system;
    }
  }
}

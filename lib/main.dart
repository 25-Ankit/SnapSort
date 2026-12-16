// App entry point, platform init, Provider setup, Material 3 theme.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/theme.dart';
import 'package:snap_index/state/media_provider.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/settings_provider.dart';
import 'package:snap_index/state/sync_provider.dart';
import 'package:snap_index/ui/screens/main_shell.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Windows uses the FFI SQLite implementation; Android keeps the native
  // sqflite plugin. The database filename and schema stay identical.
  if (Platform.isWindows) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  // Load preferences before the first frame so the saved ThemeMode, accent,
  // and AMOLED setting apply without a flash.
  final settings = SettingsProvider();
  await settings.load();

  // Prime the Photos & Videos grid from the SQLite metadata cache before the
  // first frame. The device scan continues in the background.
  final mediaProvider = MediaProvider();
  await mediaProvider.initialize(backgroundSync: true);

  runApp(SnapSortApp(settings: settings, mediaProvider: mediaProvider));
}

class SnapSortApp extends StatelessWidget {
  const SnapSortApp({super.key, this.settings, this.mediaProvider});

  /// Injectable for tests; main supplies a pre-loaded instance.
  final SettingsProvider? settings;

  /// Injectable/pre-primed media provider. When omitted a fresh provider is
  /// created lazily for tests and previews.
  final MediaProvider? mediaProvider;

  @override
  Widget build(BuildContext context) {
    final settingsProvider = settings ?? SettingsProvider();
    final media = mediaProvider;
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: settingsProvider),
        ChangeNotifierProvider(
          create: (context) => ScreenshotProvider(
            settings: context.read<SettingsProvider>(),
          ),
        ),
        ChangeNotifierProvider(
          create: (context) => SyncProvider(
            storage: context.read<ScreenshotProvider>().storage,
            settings: context.read<SettingsProvider>(),
          ),
        ),
        if (media != null)
          ChangeNotifierProvider.value(value: media)
        else
          ChangeNotifierProvider(create: (_) => MediaProvider()),
      ],
      child: Consumer<SettingsProvider>(
        builder: (context, settings, _) {
          return MaterialApp(
            title: 'SnapSort',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.buildTheme(
              brightness: Brightness.light,
              themeColorKey: settings.themeColorKey,
            ),
            darkTheme: AppTheme.buildTheme(
              brightness: Brightness.dark,
              themeColorKey: settings.themeColorKey,
              amoledDark: settings.amoledDark,
            ),
            themeMode: settings.themeMode,
            home: const MainShell(),
          );
        },
      ),
    );
  }
}

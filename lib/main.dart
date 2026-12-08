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

  // Load preferences before the first frame so the saved ThemeMode applies
  // without a light/dark flash.
  final settings = SettingsProvider();
  await settings.load();

  runApp(SnapSortApp(settings: settings));
}

class SnapSortApp extends StatelessWidget {
  const SnapSortApp({super.key, this.settings});

  /// Injectable for tests; main supplies a pre-loaded instance.
  final SettingsProvider? settings;

  @override
  Widget build(BuildContext context) {
    final settingsProvider = settings ?? SettingsProvider();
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
        ChangeNotifierProvider(create: (_) => MediaProvider()),
      ],
      child: Consumer<SettingsProvider>(
        builder: (context, settings, _) {
          return MaterialApp(
            title: 'SnapSort',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: settings.themeMode,
            home: const MainShell(),
          );
        },
      ),
    );
  }
}

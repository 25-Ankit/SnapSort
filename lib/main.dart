// App entry point, platform init, Provider setup, Material 3 theme.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:snap_index/core/theme.dart';
import 'package:snap_index/state/screenshot_provider.dart';
import 'package:snap_index/state/sync_provider.dart';
import 'package:snap_index/ui/screens/home_screen.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Windows uses the FFI SQLite implementation; Android keeps the native
  // sqflite plugin. The database filename and schema stay identical.
  if (Platform.isWindows) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  runApp(const SnapSortApp());
}

class SnapSortApp extends StatelessWidget {
  const SnapSortApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ScreenshotProvider()),
        ChangeNotifierProvider(
          create: (context) => SyncProvider(
            storage: context.read<ScreenshotProvider>().storage,
          ),
        ),
      ],
      child: MaterialApp(
        title: 'SnapSort',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightTheme,
        darkTheme: AppTheme.darkTheme,
        themeMode: ThemeMode.system,
        home: const HomeScreen(),
      ),
    );
  }
}

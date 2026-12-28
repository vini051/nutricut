import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:nutricut/app.dart';
import 'package:nutricut/data/local/app_database.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize desktop SQLite FFI seamlessly on Windows/Linux builds
  AppDatabase.ensureDesktopFfiInitialized();

  // Load Brazilian Portuguese date formatting symbols
  await initializeDateFormatting('pt_BR', null);

  // Subtle edge-to-edge dark system bars
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      systemNavigationBarColor: Colors.transparent,
    ),
  );

  runApp(
    const ProviderScope(
      child: NutriCutApp(),
    ),
  );
}

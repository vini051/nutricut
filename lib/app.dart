import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/home/home_screen.dart';

class NutriCutApp extends ConsumerWidget {
  const NutriCutApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settingsAsync = ref.watch(settingsProvider);
    final themeMode = settingsAsync.value?.themeMode ?? ThemeMode.dark;

    // Eagerly initialize decentralized GitHub Sync controller on app launch
    ref.watch(syncControllerProvider);

    return MaterialApp(
      title: AppConstants.appName,
      debugShowCheckedModeBanner: false,
      themeMode: themeMode,
      theme: AppTheme.lightTheme(),
      darkTheme: AppTheme.darkTheme(),
      locale: const Locale('pt', 'BR'),
      supportedLocales: const [
        Locale('pt', 'BR'),
        Locale('en', 'US'),
      ],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const HomeScreen(),
    );
  }
}

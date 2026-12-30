import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/repositories/settings_repository_impl.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';
import 'package:nutricut/presentation/screens/settings/settings_screen.dart';

class _FakeSecureStorageService extends SecureStorageService {
  String? _geminiKey;
  String? _githubPat;

  @override
  Future<String?> getGeminiApiKey() async => _geminiKey;

  @override
  Future<void> saveGeminiApiKey(String key) async {
    _geminiKey = key.trim().isEmpty ? null : key.trim();
  }

  @override
  Future<String?> getGithubPat() async => _githubPat;

  @override
  Future<void> saveGithubPat(String token) async {
    _githubPat = token.trim().isEmpty ? null : token.trim();
  }
}

/// Pure Dart persistent repository double for widget tests (avoids spawning
/// sqflite_common_ffi background Isolates inside Flutter's FakeAsync zone).
class _InMemoryPersistentSettingsRepo extends SettingsRepositoryImpl {
  UserSettings _stored = UserSettings.defaults();

  _InMemoryPersistentSettingsRepo() : super(AppDatabase());

  @override
  Future<UserSettings> loadSettings() async => _stored;

  @override
  Future<void> saveSettings(UserSettings settings) async {
    _stored = settings;
  }

  @override
  Future<void> saveFromSync(UserSettings settings) async {
    _stored = settings;
  }
}

class _NoOpSyncController extends SyncController {
  @override
  SyncStatusState build() =>
      const SyncStatusState(status: SyncStatusType.unconfigured);

  @override
  Future<void> triggerBackgroundPush() async {}
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('owner, repo, branch, and geminiModel survive full SQLite DB & ProviderContainer restart', () async {
    final tempDir =
        await Directory.systemTemp.createTemp('nutricut_settings_test_');
    addTearDown(() async {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    });
    final dbPath = p.join(tempDir.path, 'settings_restart.db');
    Future<String> loadTaco() =>
        File('assets/data/taco_base.json').readAsString();

    // Session 1: persist settings via Riverpod ProviderContainer
    final db1 = AppDatabase(overrideDbPath: dbPath, tacoAssetLoader: loadTaco);
    final storage1 = _FakeSecureStorageService();
    final container1 = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db1),
        secureStorageProvider.overrideWithValue(storage1),
      ],
    );

    final initial = await container1.read(settingsProvider.future);
    expect(initial.geminiModel, AppConstants.defaultGeminiModel);
    expect(initial.geminiModel, 'gemini-3.5-flash-lite');

    await container1.read(settingsProvider.notifier).updateSettings(
          initial.copyWith(
            githubOwner: 'vini051',
            githubRepo: 'nutricut-vault',
            githubBranch: 'sync-main',
            geminiModel: 'gemini-3.5-pro',
          ),
          triggerSync: false,
        );

    container1.dispose();
    await db1.close();

    // Session 2: brand-new AppDatabase + ProviderContainer simulating app restart
    final db2 = AppDatabase(overrideDbPath: dbPath, tacoAssetLoader: loadTaco);
    final storage2 = _FakeSecureStorageService();
    final container2 = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db2),
        secureStorageProvider.overrideWithValue(storage2),
      ],
    );
    addTearDown(() async {
      container2.dispose();
      await db2.close();
    });

    final reloaded = await container2.read(settingsProvider.future);
    expect(reloaded.githubOwner, 'vini051');
    expect(reloaded.githubRepo, 'nutricut-vault');
    expect(reloaded.githubBranch, 'sync-main');
    expect(reloaded.geminiModel, 'gemini-3.5-pro');

    // Direct SQLite repository load agrees as well
    final direct = await SettingsRepositoryImpl(db2).loadSettings();
    expect(direct.githubOwner, 'vini051');
    expect(direct.githubRepo, 'nutricut-vault');
    expect(direct.githubBranch, 'sync-main');
    expect(direct.geminiModel, 'gemini-3.5-pro');
  });

  testWidgets(
    'SettingsScreen shows Gemini 3.5 chips, saves short SnackBar, and restores fields across fresh ProviderScope',
    (tester) async {
      final persistentRepo = _InMemoryPersistentSettingsRepo();
      final fakeStorage = _FakeSecureStorageService();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(persistentRepo),
            secureStorageProvider.overrideWithValue(fakeStorage),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
            appVersionProvider.overrideWith((_) async => 'v1.1.0 · build 42'),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll to Gemini section in ListView and verify Gemini 3.5 shortcut chips
      final listView = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('gemini-3.5-flash'),
        300,
        scrollable: listView,
      );
      await tester.pumpAndSettle();

      expect(find.text('gemini-3.5-flash-lite'), findsWidgets);
      expect(find.text('gemini-3.5-flash'), findsOneWidget);
      expect(find.text('gemini-3.5-pro'), findsOneWidget);
      expect(find.text('gemini-2.5-flash'), findsNothing);
      expect(find.text('gemini-2.0-flash'), findsNothing);

      // Select gemini-3.5-flash chip
      await tester.tap(find.text('gemini-3.5-flash'));
      await tester.pumpAndSettle();

      // Scroll to GitHub fields and fill owner, repo, branch
      final ownerFinder = find.byKey(const Key('settings_gh_owner_field'));
      final repoFinder = find.byKey(const Key('settings_gh_repo_field'));
      final branchFinder = find.byKey(const Key('settings_gh_branch_field'));

      await tester.scrollUntilVisible(branchFinder, 300, scrollable: listView);
      await tester.pumpAndSettle();
      await tester.enterText(ownerFinder, 'vini051');
      await tester.enterText(repoFinder, 'my-diet-logs');
      await tester.enterText(branchFinder, 'production');
      await tester.pumpAndSettle();

      // Verify discrete app version footer at bottom of SettingsScreen
      final versionFinder = find.byKey(const Key('settings_app_version_text'));
      await tester.scrollUntilVisible(versionFinder, 300, scrollable: listView);
      await tester.pumpAndSettle();
      expect(versionFinder, findsOneWidget);
      expect(find.text('NutriCut v1.1.0 · build 42'), findsOneWidget);

      // Tap Salvar and verify concise SnackBar text
      await tester.tap(find.text('Salvar'));
      await tester.pumpAndSettle();
      expect(find.text('Configurações salvas'), findsOneWidget);
      expect(find.textContaining('criptografia segura!'), findsNothing);

      // Unmount completely and re-mount with a brand-new ProviderScope
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsRepositoryProvider.overrideWithValue(persistentRepo),
            secureStorageProvider.overrideWithValue(fakeStorage),
            syncControllerProvider.overrideWith(_NoOpSyncController.new),
            appVersionProvider.overrideWith((_) async => 'v1.1.0 · build 42'),
          ],
          child: MaterialApp(
            theme: AppTheme.darkTheme(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll down to verify Gemini model & GitHub fields come back pre-filled
      final listView2 = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_gemini_model_field')),
        300,
        scrollable: listView2,
      );
      await tester.pumpAndSettle();
      final modelField = tester.widget<TextField>(
        find.byKey(const Key('settings_gemini_model_field')),
      );
      expect(modelField.controller?.text, 'gemini-3.5-flash');

      await tester.scrollUntilVisible(
        find.byKey(const Key('settings_gh_branch_field')),
        300,
        scrollable: listView2,
      );
      await tester.pumpAndSettle();
      final ownerField = tester.widget<TextField>(
        find.byKey(const Key('settings_gh_owner_field')),
      );
      final repoField = tester.widget<TextField>(
        find.byKey(const Key('settings_gh_repo_field')),
      );
      final branchField = tester.widget<TextField>(
        find.byKey(const Key('settings_gh_branch_field')),
      );

      expect(ownerField.controller?.text, 'vini051');
      expect(repoField.controller?.text, 'my-diet-logs');
      expect(branchField.controller?.text, 'production');
    },
  );

  test('formatAppVersion normalizes version into v1.x.x with optional build number', () {
    expect(formatAppVersion('1.1.0'), 'v1.1.0');
    expect(formatAppVersion('1.1.0', buildNumber: '42'), 'v1.1.0 · build 42');
    expect(formatAppVersion('v1.2.3', buildNumber: ' '), 'v1.2.3');
    expect(formatAppVersion('   '), '');
  });
}

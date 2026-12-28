import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/data/local/app_database.dart';
import 'package:nutricut/domain/entities/user_settings.dart';
import 'package:nutricut/domain/repositories/settings_repository.dart';

class SettingsRepositoryImpl implements SettingsRepository {
  final AppDatabase _appDb;

  SettingsRepositoryImpl(this._appDb);

  @override
  Future<UserSettings> loadSettings() async {
    final db = await _appDb.database;
    final rows = await db.query('user_settings', where: 'id = 1', limit: 1);
    if (rows.isEmpty) {
      final defaults = UserSettings.defaults();
      await db.insert(
        'user_settings',
        defaults.toLocalDbMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return defaults;
    }
    return UserSettings.fromLocalDbMap(rows.first);
  }

  @override
  Future<void> saveSettings(UserSettings settings) async {
    final db = await _appDb.database;
    await db.insert(
      'user_settings',
      settings.toLocalDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await _appDb.markPathDirty(AppConstants.githubSettingsPath);
  }

  Future<void> saveFromSync(UserSettings settings) async {
    final db = await _appDb.database;
    await db.insert(
      'user_settings',
      settings.toLocalDbMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

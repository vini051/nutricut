import 'package:nutricut/domain/entities/user_settings.dart';

abstract class SettingsRepository {
  Future<UserSettings> loadSettings();
  Future<void> saveSettings(UserSettings settings);
}

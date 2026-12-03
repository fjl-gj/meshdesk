import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppLanguage { system, zh, en }

class AppStrings extends ChangeNotifier {
  AppStrings._();
  static final AppStrings instance = AppStrings._();

  static const _prefKey = 'meshdesk_lang_v1';
  AppLanguage _language = AppLanguage.system;

  AppLanguage get language => _language;

  bool get isEn {
    switch (_language) {
      case AppLanguage.en:
        return true;
      case AppLanguage.zh:
        return false;
      case AppLanguage.system:
        final code =
            PlatformDispatcher.instance.locale.languageCode.toLowerCase();
        return code != 'zh';
    }
  }

  Locale? get materialLocale => switch (_language) {
        AppLanguage.zh => const Locale('zh', 'CN'),
        AppLanguage.en => const Locale('en', 'US'),
        AppLanguage.system => null,
      };

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefKey);
    _language = switch (raw) {
      'zh' => AppLanguage.zh,
      'en' => AppLanguage.en,
      _ => AppLanguage.system,
    };
    notifyListeners();
  }

  Future<void> setLanguage(AppLanguage lang) async {
    if (_language == lang) return;
    _language = lang;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    final val = switch (lang) {
      AppLanguage.zh => 'zh',
      AppLanguage.en => 'en',
      AppLanguage.system => 'system',
    };
    await prefs.setString(_prefKey, val);
  }

  void notifySystemLocaleChanged() {
    if (_language == AppLanguage.system) {
      notifyListeners();
    }
  }
}

/// Concise bilingual helper: follows OS language by default, or user override.
class S {
  static bool get isEn => AppStrings.instance.isEn;
  static String t(String zh, String en) => isEn ? en : zh;
}

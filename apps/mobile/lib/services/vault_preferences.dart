import 'app_preferences.dart';
import 'prompt_template_store.dart';
import 'workspace_prefs.dart';

/// Optional contents of the encrypted vault. Never includes drafts or chat history.
class VaultPreferences {
  static Future<Map<String, dynamic>> export() async {
    final workspace = WorkspacePrefs.instance;
    final templates = PromptTemplateStore.instance;
    await workspace.ensureLoaded();
    await templates.ensureLoaded();
    final settings = AppPreferences.instance;
    return {
      'pinnedProjects': workspace.pinnedProjects.toList(),
      'pinnedSessions': workspace.pinnedSessions.toList(),
      'watched': workspace.watchedSessions.toList(),
      'templates': templates.templates.map((t) => t.toJson()).toList(),
      'startTab': settings.startTab.name,
      'projectsView': settings.defaultProjectsView,
      'syncInterval': settings.syncIntervalSeconds,
      'messageLimit': settings.initialMessageLimit,
      'notify': settings.taskNotificationsEnabled,
      'haptic': settings.hapticEnabled,
    };
  }

  static Future<void> restore(dynamic raw) async {
    if (raw is! Map<String, dynamic>) return;
    Iterable<String> strings(String key) => raw[key] is List
        ? (raw[key] as List).whereType<String>().where((s) => s.isNotEmpty)
        : const [];
    final workspace = WorkspacePrefs.instance;
    await workspace.mergePins(strings('pinnedSessions'), strings('pinnedProjects'));
    await workspace.mergeWatchedFromSync(strings('watched'));
    if (raw['templates'] is List) {
      await PromptTemplateStore.instance.mergeBackup(raw['templates']);
    }
    bool? flag(String key) => raw[key] is bool ? raw[key] as bool : null;
    await AppPreferences.instance.update(
      startTab: StartTabPref.values.where((t) => t.name == raw['startTab']).firstOrNull,
      defaultProjectsView: flag('projectsView'),
      syncIntervalSeconds: const [5, 10, 30].contains(raw['syncInterval'])
          ? raw['syncInterval'] as int
          : null,
      initialMessageLimit: const [5, 15, 30].contains(raw['messageLimit'])
          ? raw['messageLimit'] as int
          : null,
      taskNotificationsEnabled: flag('notify'),
      hapticEnabled: flag('haptic'),
    );
  }
}

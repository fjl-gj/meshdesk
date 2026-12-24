import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/services/app_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('idle monitoring is opt-in, persists, and resets with background tasks', () async {
    final prefs = AppPreferences.instance;
    SharedPreferences.setMockInitialValues({'meshdesk_pref_background_tasks_v1': true});
    await prefs.load();
    expect(prefs.keepWatching, isFalse);
    await prefs.update(keepWatching: true);
    await prefs.load();
    expect(prefs.keepWatching, isTrue);
    await prefs.update(backgroundTasks: false);
    await prefs.load();
    expect(prefs.keepWatching, isFalse);
    await prefs.update(backgroundTasks: true);
    expect(prefs.keepWatching, isFalse);
  });

  test('AppPreferences defaults to projects-first view and persists updates', () async {
    SharedPreferences.setMockInitialValues({
      'meshdesk_sessions_d1': '[]',
      'meshdesk_draft_s1': 'draft',
      'meshdesk_devices_v1': 'keep',
    });
    final prefs = AppPreferences.instance;
    await prefs.load();
    expect(prefs.startTab, StartTabPref.auto);
    expect(prefs.defaultProjectsView, isTrue);
    expect(prefs.syncIntervalSeconds, 10);
    expect(prefs.initialMessageLimit, 5);

    await prefs.update(
      startTab: StartTabPref.sessions,
      defaultProjectsView: false,
      syncIntervalSeconds: 5,
      initialMessageLimit: 15,
      taskNotificationsEnabled: false,
    );
    await prefs.load();
    expect(prefs.startTab, StartTabPref.sessions);
    expect(prefs.defaultProjectsView, isFalse);
    expect(prefs.syncIntervalSeconds, 5);
    expect(prefs.initialMessageLimit, 15);
    expect(prefs.taskNotificationsEnabled, isFalse);

    final cleared = await prefs.clearRuntimeCaches();
    expect(cleared, 2);
    final sp = await SharedPreferences.getInstance();
    expect(sp.getString('meshdesk_devices_v1'), 'keep');
  });
}

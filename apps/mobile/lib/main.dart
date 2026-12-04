import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'app_theme.dart';
import 'l10n/app_strings.dart';
import 'screens/main_shell_screen.dart';
import 'services/app_preferences.dart';
import 'services/app_updater.dart';
import 'services/device_repository.dart';
import 'services/relay_repository.dart';
import 'services/voice_service.dart';
import 'services/workspace_prefs.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Future.wait([
    AppUpdater.resolveCurrentVersion(),
    AppStrings.instance.load(),
    AppPreferences.instance.load(),
    VoiceService.instance.load(),
    WorkspacePrefs.instance.ensureLoaded(),
  ]);
  final repo = DeviceRepository()..load();
  final relayRepo = RelayRepository()..load();
  runApp(MeshDeskApp(repo: repo, relayRepo: relayRepo));
}

class MeshDeskApp extends StatefulWidget {
  const MeshDeskApp({
    super.key,
    required this.repo,
    this.relayRepo,
  });

  final DeviceRepository repo;
  final RelayRepository? relayRepo;

  @override
  State<MeshDeskApp> createState() => _MeshDeskAppState();
}

class _MeshDeskAppState extends State<MeshDeskApp>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    AppStrings.instance.notifySystemLocaleChanged();
  }

  @override
  Widget build(BuildContext context) {
    final relays = widget.relayRepo ?? RelayRepository();
    return ListenableBuilder(
      listenable: Listenable.merge([widget.repo, AppStrings.instance]),
      builder: (context, _) => ShadApp.custom(
        themeMode: widget.repo.themeMode,
        theme: AppTheme.shadLight(),
        darkTheme: AppTheme.shadDark(),
        appBuilder: (context) => MaterialApp(
          title: 'MeshDesk',
          debugShowCheckedModeBanner: false,
          locale: AppStrings.instance.materialLocale,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: widget.repo.themeMode,
          builder: (context, child) => ShadAppBuilder(child: child!),
          home: MainShellScreen(deviceRepo: widget.repo, relayRepo: relays),
        ),
      ),
    );
  }
}

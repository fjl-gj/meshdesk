import 'dart:async';
import 'dart:ui';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'app_theme.dart';
import 'l10n/app_strings.dart';
import 'screens/main_shell_screen.dart';
import 'services/app_preferences.dart';
import 'services/app_updater.dart';
import 'services/cloud_account_service.dart';
import 'services/native_bridge.dart';
import 'services/device_repository.dart';
import 'services/direct_bridge_client.dart';
import 'services/project_view_preferences.dart';
import 'services/relay_repository.dart';
import 'services/voice_service.dart';
import 'services/workspace_prefs.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    debugPrint('Uncaught async error: $error');
    return true;
  };
  ErrorWidget.builder = (details) => Directionality(
        textDirection: TextDirection.ltr,
        child: ColoredBox(
          color: const Color(0xFF18181B),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              S.t('⚠ 该块渲染异常，已自动隔离以免影响对话', '⚠ Block render error isolated'),
              style: const TextStyle(
                color: Color(0xFFFAFAFA),
                fontSize: 12,
                decoration: TextDecoration.none,
              ),
            ),
          ),
        ),
      );
  await Future.wait([
    AppUpdater.resolveCurrentVersion(),
    AppStrings.instance.load(),
    AppPreferences.instance.load(),
    ProjectViewPreferences.initialize(),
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
  final GlobalKey<NavigatorState> _navKey = GlobalKey<NavigatorState>();

  final _cloud = CloudAccountService.instance;
  Timer? _retry;
  bool _foreground = true;

  void _scheduleRetry() {
    _retry?.cancel();
    if (_foreground && _cloud.retryPending && !_cloud.loading) {
      _retry = Timer(const Duration(seconds: 30), _networkChanged);
    }
  }

  void _networkChanged() {
    if (!_foreground || NativeBridge.networkTransportNotifier.value == 'none') return;
    if (_cloud.retryPending) unawaited(_cloud.ensureLoaded());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _cloud.addListener(_scheduleRetry);
    NativeBridge.networkTransportNotifier.addListener(_networkChanged);
    NativeBridge.networkPathNotifier.addListener(_networkChanged);
    unawaited(_cloud.ensureLoaded());
  }

  @override
  void dispose() {
    _retry?.cancel();
    _cloud.removeListener(_scheduleRetry);
    NativeBridge.networkTransportNotifier.removeListener(_networkChanged);
    NativeBridge.networkPathNotifier.removeListener(_networkChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _retry?.cancel();
    if (_foreground) {
      DirectBridgeClient.resetConnectionPool();
      unawaited(_cloud.refresh());
    }
  }

  @override
  void didChangeLocales(List<Locale>? locales) {
    AppStrings.instance.notifySystemLocaleChanged();
  }

  @override
  Widget build(BuildContext context) {
    final relays = widget.relayRepo ?? RelayRepository();
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.repo.themeModeNotifier,
        AppStrings.instance,
      ]),
      builder: (context, _) => ShadApp.custom(
        themeMode: widget.repo.themeMode,
        theme: AppTheme.shadLight(),
        darkTheme: AppTheme.shadDark(),
        appBuilder: (context) => MaterialApp(
          navigatorKey: _navKey,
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

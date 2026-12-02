import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import 'app_theme.dart';
import 'screens/main_shell_screen.dart';
import 'services/app_updater.dart';
import 'services/device_repository.dart';
import 'services/relay_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppUpdater.resolveCurrentVersion();
  final repo = DeviceRepository()..load();
  final relayRepo = RelayRepository()..load();
  runApp(MeshDeskApp(repo: repo, relayRepo: relayRepo));
}

class MeshDeskApp extends StatelessWidget {
  const MeshDeskApp({
    super.key,
    required this.repo,
    this.relayRepo,
  });

  final DeviceRepository repo;
  final RelayRepository? relayRepo;

  @override
  Widget build(BuildContext context) {
    final relays = relayRepo ?? RelayRepository();
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) => ShadApp.custom(
        themeMode: repo.themeMode,
        theme: AppTheme.shadLight(),
        darkTheme: AppTheme.shadDark(),
        appBuilder: (context) => MaterialApp(
          title: 'MeshDesk',
          debugShowCheckedModeBanner: false,
          theme: AppTheme.light(),
          darkTheme: AppTheme.dark(),
          themeMode: repo.themeMode,
          builder: (context, child) => ShadAppBuilder(child: child!),
          home: MainShellScreen(deviceRepo: repo, relayRepo: relays),
        ),
      ),
    );
  }
}

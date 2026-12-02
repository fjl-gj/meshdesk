import 'package:material_ui/material_ui.dart';
import 'app_theme.dart';
import 'screens/home_screen.dart';
import 'services/device_repository.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final repo = DeviceRepository()..load();
  runApp(MeshDeskApp(repo: repo));
}

class MeshDeskApp extends StatelessWidget {
  const MeshDeskApp({super.key, required this.repo});
  final DeviceRepository repo;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: repo,
      builder: (context, _) => MaterialApp(
        title: 'MeshDesk',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        themeMode: repo.themeMode,
        home: HomeScreen(repo: repo),
      ),
    );
  }
}

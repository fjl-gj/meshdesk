import 'package:material_ui/material_ui.dart';
import '../l10n/app_strings.dart';
import '../widgets/voice_settings_card.dart';

class VoiceSettingsScreen extends StatelessWidget {
  const VoiceSettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: AppStrings.instance,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text(S.t('语音助手设置', 'Voice Assistant')),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: const [
            VoiceSettingsCard(),
          ],
        ),
      ),
    );
  }
}

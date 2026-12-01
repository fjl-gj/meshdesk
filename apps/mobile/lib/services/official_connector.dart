import 'package:material_ui/material_ui.dart';
import 'package:flutter_custom_tabs/flutter_custom_tabs.dart';

class OfficialConnector {
  static Future<void> open(BuildContext context, String url) async {
    final theme = Theme.of(context);
    final uri = Uri.parse(url);
    await launchUrl(
      uri,
      customTabsOptions: CustomTabsOptions(
        colorSchemes: CustomTabsColorSchemes.defaults(
          toolbarColor: theme.colorScheme.surface,
        ),
        urlBarHidingEnabled: true,
        showTitle: true,
        shareState: CustomTabsShareState.on,
        closeButton: CustomTabsCloseButton(
          icon: CustomTabsCloseButtonIcons.back,
        ),
      ),
    );
  }
}

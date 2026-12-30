import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/widgets/agent_brand_logo.dart';
import 'package:meshdesk_mobile/widgets/device_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final dark in [false, true]) {
    final tone = dark ? 'dark' : 'light';
    final files = {
      'openai': 'openai-$tone.svg',
      'chatgpt': 'openai-$tone.svg',
      'codex': 'codex.png',
      'gemini': 'gemini.png',
      'dsh': 'deepseek.svg',
      'deepseek': 'deepseek.svg',
      'claude': 'claude.svg',
      'anthropic': 'claude.svg',
      'antigravity': 'antigravity.png',
      'opencode': 'opencode-$tone.svg',
      'workbuddy': 'workbuddy.png',
    };

    test('all $tone brand assets decode offline and resolve independently', () async {
      for (final item in files.entries) {
        expect(AgentBrandLogo.assetFor(item.key, dark: dark), 'assets/brands/${item.value}');
      }
      expect(AgentBrandLogo.assetFor(' ChatGPT ', dark: dark), 'assets/brands/openai-$tone.svg');
      expect(AgentBrandLogo.assetFor(null, dark: dark), isNull);
      expect(AgentBrandLogo.assetFor('local-only', dark: dark), isNull);
      for (final file in files.values.toSet()) {
        final path = 'assets/brands/$file';
        if (file.endsWith('.svg')) {
          final picture = await vg.loadPicture(SvgAssetLoader(path), null);
          expect(picture.size.isEmpty, isFalse, reason: file);
          picture.picture.dispose();
        } else {
          final data = await rootBundle.load(path);
          final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
          final image = (await codec.getNextFrame()).image;
          expect(image.width, greaterThan(160), reason: file);
          expect(image.width, image.height, reason: file);
          image.dispose();
          codec.dispose();
        }
      }
    });

    testWidgets('small $tone marks keep the requested footprint and use current theme', (t) async {
      await t.pumpWidget(
        MaterialApp(
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          home: Scaffold(
            body: Wrap(
              children: [
                for (final name in [...files.keys, null, 'unknown'])
                  AgentBrandLogo(providerId: name, size: 17, withBadge: false),
              ],
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.byType(Icon), findsNWidgets(2));
      expect(find.byType(SvgPicture), findsNWidgets(7));
      expect(find.byType(Image), findsNWidgets(4));
      for (final widget in find.byType(AgentBrandLogo).evaluate()) {
        expect(t.getSize(find.byWidget(widget.widget)), const Size.square(17));
      }
      final blossom = t.widget<SvgPicture>(find.byType(SvgPicture).first);
      expect((blossom.bytesLoader as SvgAssetLoader).assetName, 'assets/brands/openai-$tone.svg');
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('device branding follows recognised links and keeps the host fallback', (t) async {
    for (final (mode, url, provider) in [
      (ConnectionMode.officialTunnel, 'https://chatgpt.com/codex', 'codex'),
      (ConnectionMode.officialTunnel, 'https://claude.ai/code/foo', 'claude'),
      (
        ConnectionMode.officialTunnel,
        'https://accounts.google.com/AccountChooser?continue=https%3A%2F%2Fantigravity.google.com%2Fr%2Fabc',
        'antigravity',
      ),
      (ConnectionMode.officialTunnel, 'https://studio.invalid/claude.ai/code', null),
      (ConnectionMode.directBridge, 'https://studio.invalid', null),
    ]) {
      await t.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(
            body: DeviceCard(
              device: RemoteDevice(
                id: 'host',
                name: 'Studio',
                mode: mode,
                endpoint: url,
                createdAt: DateTime.utc(2026),
              ),
              onConnect: () {},
              onTogglePin: () {},
              onEdit: () {},
              onCopyLink: () {},
              onDelete: () {},
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      final logos = t.widgetList<AgentBrandLogo>(find.byType(AgentBrandLogo));
      expect(logos.map((logo) => logo.providerId), [?provider]);
      expect(t.takeException(), isNull);
    }
  });
}

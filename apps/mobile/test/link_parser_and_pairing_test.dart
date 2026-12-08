import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/services/link_parser.dart';
import 'package:meshdesk_mobile/widgets/add_device_sheet.dart';

void main() {
  group('LinkParser._parsePairUri TLS defaults', () {
    test('defaults public relay domain without port to HTTPS when tls omitted', () {
      final parsed = LinkParser.parse(
        'meshdesk-pair://relay.meshdeskai.com/r/node1?code=abc&pub=xyz',
      );
      expect(parsed, isNotNull);
      expect(parsed!.endpoint, 'https://relay.meshdeskai.com/r/node1');
      expect(parsed.needsE2eePairing, isTrue);
    });

    test('respects explicit tls=0 on public domain', () {
      final parsed = LinkParser.parse(
        'meshdesk-pair://relay.example.com/r/node1?code=abc&pub=xyz&tls=0',
      );
      expect(parsed, isNotNull);
      expect(parsed!.endpoint, 'http://relay.example.com/r/node1');
    });

    test('keeps LAN IP with port on HTTP by default', () {
      final parsed = LinkParser.parse(
        'meshdesk-pair://192.168.1.50:7890?code=abc&pub=xyz',
      );
      expect(parsed, isNotNull);
      expect(parsed!.endpoint, 'http://192.168.1.50:7890');
    });
  });

  testWidgets('AddDeviceSheet disables autocorrect and suggestions on link field', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: AddDeviceSheet(),
        ),
      ),
    );
    final linkField = tester.widget<TextField>(find.byType(TextField).first);
    expect(linkField.autocorrect, isFalse);
    expect(linkField.enableSuggestions, isFalse);
    expect(linkField.keyboardType, TextInputType.url);
  });
}

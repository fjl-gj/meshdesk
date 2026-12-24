import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meshdesk_mobile/services/voice_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('VoiceService.extractSpokenSummary', () {
    test('strips code blocks, markdown symbols, tables and links', () {
      const md = '''
### 修复已完成

我已经修复了 [ci.yml](https://github.com/fjl-gj/meshdesk) 中的构建错误，所有测试均已通过。

```yaml
runs-on: macos-latest
```

| 平台 | 状态 |
| --- | --- |
| macOS | 通过 |
''';
      final spoken = VoiceService.extractSpokenSummary(md);
      expect(spoken, contains('修复已完成'));
      expect(spoken, contains('ci.yml'));
      expect(spoken.contains('```'), isFalse);
      expect(spoken.contains('runs-on'), isFalse);
      expect(spoken.contains('https://'), isFalse);
      expect(spoken.contains('---'), isFalse);
    });

    test('detects zh vs en speech language', () {
      expect(VoiceService.detectSpeechLang('任务已完成，请查收。'), 'zh');
      expect(
        VoiceService.detectSpeechLang('All tests passed successfully.'),
        'en',
      );
    });
  });

  group('VoiceService.transcribeFile', () {
    test('sends multipart request with Bearer token and deletes temp wav', () async {
      SharedPreferences.setMockInitialValues({});
      const channel = MethodChannel('com.meshdesk.app/device_info');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'readVoiceKey' ? '' : true,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await VoiceService.instance.load();
      await VoiceService.instance.saveConfig(
        apiKey: 'sk-test-dummy-token',
        model: 'FunAudioLLM/SenseVoiceSmall',
      );

      final tmp = await File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}md_test_voice.wav',
      ).writeAsBytes(List<int>.filled(64, 0));
      expect(await tmp.exists(), isTrue);

      String? capturedAuth;
      String? capturedContentType;
      final mockClient = MockClient((req) async {
        capturedAuth = req.headers['Authorization'];
        capturedContentType = req.headers['content-type'];
        return http.Response(
          jsonEncode({'text': '帮我查看一下 git status'}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final text = await VoiceService.instance.transcribeFile(
        tmp.path,
        httpClient: mockClient,
      );
      expect(text, '帮我查看一下 git status');
      expect(capturedAuth, 'Bearer sk-test-dummy-token');
      expect(capturedContentType, contains('multipart/form-data'));
      expect(await tmp.exists(), isFalse);
    });
  });
}

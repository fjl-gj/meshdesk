import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/services/cloud_account_service.dart';
import 'package:meshdesk_mobile/services/native_bridge.dart';
import 'package:meshdesk_mobile/services/voice_service.dart';
import 'package:meshdesk_mobile/services/voice_terms.dart';
import 'package:meshdesk_mobile/widgets/voice_record_button.dart';
import 'package:meshdesk_mobile/widgets/voice_settings_card.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('com.meshdesk.app/device_info');
  final voice = VoiceService.instance;
  final account = CloudAccountService.instance;
  final calls = <String>[];
  var stored = '';
  var headset = false;
  String? completed;
  var muted = false;
  final quota = {'enabled': true, 'remainingSeconds': 55, 'limitSeconds': 60};
  final audio = Uint8List.fromList(List.generate(90, (i) => i));
  const rid = '00000000000000000000000000000001';
  http.Response json(Object v, [int code = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(v)), code);
  http.Client identity() => MockClient((r) async {
    switch (r.url.path) {
      case '/account-api/auth/login':
        return json({'sessionToken': 'local-session'});
      case '/account-api/auth/me':
        return json({
          'authenticated': true,
          'user': {'id': 'test-user'},
        });
      case '/account-api/voice/quota':
        return json(quota);
      default:
        return json({});
    }
  });
  Future<void> login() => http.runWithClient(
    () => account.login('test@example.invalid', 'dummy'),
    identity,
  );

  setUp(() async {
    calls.clear();
    stored = '';
    headset = false;
    completed = null;
    muted = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'readVoiceKey':
          return stored;
        case 'writeVoiceKey':
          stored = call.arguments['value'];
          return true;
        case 'isHeadsetAudioConnected':
          return headset;
        case 'speakText':
          return {'ok': true, 'speechId': 'current', 'muted': muted};
        case 'isSpeaking':
          return false;
        case 'completedSpeechId':
          return completed;
        case 'getRecordingLevel':
          return 0.1;
        default:
          return true;
      }
    });
    SharedPreferences.setMockInitialValues({});
    await voice.load();
  });
  tearDown(() async {
    voice.focus(null);
    await voice.stopSpeaking();
    if (account.isLoggedIn) await http.runWithClient(account.logout, identity);
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('official voice requires account and consent, posts WAV to fixed origin and updates usage', () async {
    expect(voice.custom, isFalse);
    var uploads = 0;
    final client = MockClient((r) async {
      uploads++;
      expect(
        r.url.toString(),
        'https://account.meshdeskai.com/account-api/voice/transcribe',
      );
      expect(r.followRedirects, isFalse);
      expect(r.headers['Authorization'], 'Bearer local-session');
      expect(r.headers['Content-Type'], 'audio/wav');
      expect(r.headers['X-Voice-Request-Id'], rid);
      expect(r.bodyBytes, audio);
      return json({'text': '查询任务', 'quota': quota});
    });
    Future<String> send() =>
        voice.transcribe(audio, requestId: rid, httpClient: client);
    await expectLater(send(), throwsA(isA<VoiceError>()));
    await login();
    expect(voice.isConfigured, isTrue);
    await expectLater(send(), throwsA(isA<VoiceError>()));
    expect(uploads, 0);
    await voice.consent();
    expect(await send(), '查询任务');
    expect(voice.quota?.remaining, 55);
    expect(uploads, 1);
    expect(stored, isEmpty);
  });

  test(
    'quota failure never falls through to a third party or repeats a request',
    () async {
      await login();
      await voice.consent();
      var calls = 0;
      final client = MockClient((r) async {
        calls++;
        return json({
          'code': 'quota_exceeded',
          'quota': {...quota, 'remainingSeconds': 0},
        }, 429);
      });
      await expectLater(
        voice.transcribe(audio, requestId: rid, httpClient: client),
        throwsA(isA<VoiceError>().having((e) => e.retry, 'retry', false)),
      );
      expect(calls, 1);
      expect(voice.quota?.remaining, 0);
    },
  );

  test(
    'preflight rejects stale or exhausted credit without clearing login',
    () async {
      await login();
      await voice.consent();
      await http.runWithClient(voice.refreshQuota, identity);
      expect(voice.canRecord, isTrue);
      await http.runWithClient(
        voice.refreshQuota,
        () => MockClient((_) async => json({}, 503)),
      );
      expect(voice.canRecord, isFalse);
      expect(account.isLoggedIn, isTrue);
      await http.runWithClient(
        voice.refreshQuota,
        () => MockClient((_) async => json({...quota, 'remainingSeconds': 0})),
      );
      expect(voice.canRecord, isFalse);
      await http.runWithClient(voice.refreshQuota, identity);
      expect(voice.canRecord, isTrue);
    },
  );

  test('logout during upload invalidates the pending transcript and account balance', () async {
    await login();
    await voice.consent();
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    final result = voice.transcribe(
      audio,
      requestId: rid,
      httpClient: MockClient((r) async {
        started.complete();
        return pending.future;
      }),
    );
    await started.future;
    await http.runWithClient(account.logout, identity);
    pending.complete(json({'text': 'late command', 'quota': quota}));
    await expectLater(result, throwsA(isA<VoiceError>()));
    expect(voice.quota, isNull);
    expect(voice.needsConsent, isTrue);
  });

  test('legacy custom settings migrate once, require HTTPS and never persist a plaintext key', () async {
    const pref = 'meshdesk_voice_api_key_v1';
    SharedPreferences.setMockInitialValues({pref: 'fixture'});
    await voice.load();
    expect(voice.custom, isTrue);
    expect(stored, 'fixture');
    expect((await SharedPreferences.getInstance()).containsKey(pref), isFalse);
    await expectLater(
      voice.saveConfig(apiUrl: 'http://example.invalid'),
      throwsA(isA<VoiceError>()),
    );
    await voice.saveConfig(apiKey: 'replacement');
    expect((await SharedPreferences.getInstance()).containsKey(pref), isFalse);
    await voice.saveConfig(apiKey: '');
    expect(stored, isEmpty);
    expect(voice.custom, isFalse);
  });

  test(
    'failed transcription deletes local WAV without leaking a provider error',
    () async {
      final dir = await Directory.systemTemp.createTemp('md-voice-test');
      addTearDown(() => dir.delete());
      final wav = await File('${dir.path}/voice.wav').writeAsBytes(audio);
      await voice.saveConfig(apiKey: 'custom-test');
      await expectLater(
        voice.transcribeFile(
          wav.path,
          httpClient: MockClient(
            (_) async => http.Response('private provider error', 503),
          ),
        ),
        throwsA(
          isA<VoiceError>()
              .having((e) => e.retry, 'retry', true)
              .having(
                (e) => e.toString().contains('private'),
                'private data',
                false,
              ),
        ),
      );
      expect(await wav.exists(), isFalse);
    },
  );

  test(
    'voice loop respects playback, foreground PC, headset and interruption',
    () async {
      voice.focus('office');
      await voice.saveConfig(
        autoSend: true,
        continuousLoop: true,
        ttsEnabled: false,
      );
      await voice.speakReplyIfEligible('hidden', destination: 'office');
      await voice.saveConfig(ttsEnabled: true, ttsHeadsetOnly: true);
      await voice.speakReplyIfEligible('speaker', destination: 'office');
      headset = true;
      await voice.speakReplyIfEligible('other', destination: 'home');
      expect(calls.where((s) => s == 'speakText'), isEmpty);
      voice.armLoop('office');
      await voice.speakReplyIfEligible('ok', destination: 'office');
      expect(calls.where((s) => s == 'speakText'), hasLength(1));
      NativeBridge.headsetDisconnected.value++;
      await Future<void>.delayed(Duration.zero);
      expect(voice.speakingMessageId, isNull);
    },
  );

  test(
    'auto-send is opt-in and never includes another draft or image',
    () async {
      bool send({bool edit = false, bool draft = false, bool image = false}) =>
          voice.shouldSend(edit: edit, hasDraft: draft, hasAttachment: image);
      expect(send(), isFalse);
      await voice.saveConfig(continuousLoop: true);
      expect(voice.continuousLoop, isTrue);
      expect(voice.loopEnabled, isFalse);
      await voice.saveConfig(autoSend: true, continuousLoop: true);
      expect(voice.loopEnabled, isTrue);
      expect(send(), isTrue);
      expect(send(edit: true), isFalse);
      expect(send(draft: true), isFalse);
      expect(send(image: true), isFalse);
      await voice.saveConfig(ttsEnabled: false);
      await voice.saveConfig(ttsEnabled: true);
      expect(voice.continuousLoop, isFalse);
    },
  );

  testWidgets(
    'only explicit completion of the current audible reply permits the next mic turn',
    (tester) async {
      voice.focus('office');
      headset = true;
      await voice.saveConfig(autoSend: true, continuousLoop: true);
      final initial = voice.loopListenTick.value;
      Future<void> reply(
        String? id, {
        bool arm = true,
        bool silent = false,
      }) async {
        completed = id;
        muted = silent;
        if (arm) voice.armLoop('office');
        await voice.speakReplyIfEligible('hello', destination: 'office');
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(voice.speakingMessageId, isNull);
      }

      await reply(null);
      await reply('previous');
      await reply('current', silent: true);
      await reply('current', arm: false);
      expect(voice.loopListenTick.value, initial);
      await reply('current');
      expect(voice.loopListenTick.value, initial + 1);
    },
  );

  testWidgets('new account has no key prompt on a narrow screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ShadApp.custom(
        themeMode: ThemeMode.dark,
        darkTheme: AppTheme.shadDark(),
        appBuilder: (_) => MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(
            body: SingleChildScrollView(child: VoiceSettingsCard()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('MeshDesk'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'changing chat cancels mic and prevents a stale release from transcribing',
    (tester) async {
      await voice.saveConfig(apiKey: 'test');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      voice.focus('office');
      final results = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            body: VoiceHoldToTalkBar(
              disabled: false,
              destination: 'office',
              onTranscribed: results.add,
              onError: results.add,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final finger = await tester.startGesture(
        tester.getCenter(find.textContaining(RegExp('按住|Hold to Talk'))),
      );
      await tester.pump();
      expect(calls, contains('startRecording'));
      voice.focus('other');
      await tester.pump();
      await finger.up();
      await tester.pumpAndSettle();
      expect(calls, contains('cancelRecording'));
      expect(calls, isNot(contains('stopRecording')));
      expect(results, isEmpty);
      expect(voice.recording, isFalse);
    },
  );
  test(
    'repair programming terms only in context and route corrections to review',
    () async {
      const mixed = '检查gith上的代码运行fltter测试。';
      expect(VoiceTerms.normalize(mixed), '检查GitHub上的代码运行Flutter测试。');
      expect(
        VoiceTerms.normalize('查看 git hub 项目并在 vs code 运行 flutter 测试'),
        '查看 GitHub 项目并在 VS Code 运行 Flutter 测试',
      );
      for (final t in [
        'gith',
        '检查变量 gith 和 fltter 的代码',
        '打开项目 /tmp/gith/code 和 https://gith.io',
        '仓库名是 `gith`，执行 --fltter',
        '部署 gith.api v_flutter gith/foo flutter.sh',
        '先不要提交代码，等我确认。',
        '切换到办公室的电脑。',
      ]) {
        expect(VoiceTerms.normalize(t), t);
      }
      await login();
      await voice.consent();
      var review = false;
      final result = await voice.transcribe(
        audio,
        requestId: rid,
        httpClient: MockClient((_) async => json({'text': mixed})),
        onReview: () => review = true,
      );
      expect(result, '检查GitHub上的代码运行Flutter测试。');
      expect(review, isTrue);
    },
  );

  test('lost reply checks receipt with digest and never reuploads a completed clip', () async {
    await login();
    await voice.consent();
    var posts = 0, lookups = 0;
    var review = false;
    final api = MockClient((r) async {
      expect(r.headers['X-Voice-Request-Id'], rid);
      if (r.method == 'POST') {
        posts++;
        throw const SocketException('response dropped');
      }
      lookups++;
      expect(r.url.path, '/account-api/voice/result');
      expect(r.url.query, isEmpty);
      expect(r.headers['X-Voice-SHA256'], matches(RegExp(r'^[a-f0-9]{64}$')));
      expect(r.bodyBytes, isEmpty);
      if (lookups == 1) return json({'code': 'in_progress'}, 202);
      return json({'text': '已恢复', 'quota': quota});
    });
    expect(
      await voice.transcribe(
        audio,
        requestId: rid,
        httpClient: api,
        onReview: () => review = true,
      ),
      '已恢复',
    );
    expect([posts, lookups, review], [1, 2, true]);
    expect(voice.quota?.remaining, 55);
  });

  test(
    'missing receipt permits one bounded reupload, keeping bytes and ID',
    () async {
      await login();
      await voice.consent();
      final methods = <String>[];
      final api = MockClient((r) async {
        methods.add(r.method);
        expect(r.headers['X-Voice-Request-Id'], rid);
        if (r.method == 'GET') return json({'code': 'missing'}, 404);
        expect(r.bodyBytes, audio);
        if (methods.length == 1) throw http.ClientException('no internet');
        return json({'text': 'ok'});
      });
      expect(
        await voice.transcribe(audio, requestId: rid, httpClient: api),
        'ok',
      );
      expect(methods, ['POST', 'GET', 'POST']);
    },
  );

  test('switching sessions during retry backoff suppresses recovery', () async {
    await login();
    await voice.consent();
    voice.focus('PC1/chat');
    var count = 0;
    final api = MockClient((_) async {
      count++;
      throw TimeoutException('offline');
    });
    final f = voice.transcribe(
      audio,
      requestId: rid,
      httpClient: api,
      onReview: () {
        voice.focus('PC2/chat');
      },
    );
    await expectLater(f, throwsA(isA<VoiceError>()));
    expect(count, 1);
  });

  test(
    'gzip is negotiated, preserves raw digest and resets on interrupt',
    () async {
      await login();
      await voice.consent();
      final wav = Uint8List(100000);
      final sha = (await Sha256().hash(wav)).bytes
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      var lookups = 0, posts = 0, prepares = 0;
      final requests = <http.Request>[];
      await http.runWithClient(
        () async {
          await voice.refreshQuota(prepare: true);
          await voice.warmDuringRecording();
          expect(await voice.transcribe(wav, requestId: rid), 'ok');
          voice.interrupt();
          await voice.transcribe(wav, requestId: rid);
          voice.interrupt();
        },
        () => MockClient((r) async {
          if (r.url.path.endsWith('/quota')) {
            prepares++;
            return http.Response(
              jsonEncode(quota),
              200,
              headers: {'x-voice-accept-encoding': 'gzip'},
            );
          }
          requests.add(r);
          if (r.url.path.endsWith('/result')) {
            lookups++;
          } else if (++posts == 1) {
            throw const SocketException('response dropped');
          }
          return json({'text': 'ok', 'quota': quota});
        }),
      );
      expect([posts, lookups, prepares], [2, 1, 1]);
      expect(requests[0].headers['Content-Encoding'], 'gzip');
      expect(gzip.decode(requests[0].bodyBytes), wav);
      expect(requests[1].headers['X-Voice-SHA256'], sha);
      expect(requests[1].headers['Content-Encoding'], isNull);
      expect(requests[2].headers['Content-Encoding'], isNull);
      expect(requests[2].bodyBytes, wav);
    },
  );

  test(
    'optional recording warmup cannot discard the last usable quota',
    () async {
      await login();
      await voice.consent();
      await http.runWithClient(() => voice.refreshQuota(), identity);
      expect(voice.canRecord, isTrue);
      var n = 0;
      await http.runWithClient(
        () => voice.warmDuringRecording(),
        () => MockClient((r) async {
          n++;
          expect(r.headers['X-Voice-Prepare'], '1');
          return json({}, 429);
        }),
      );
      expect(n, 1);
      expect(voice.canRecord, isTrue);
      expect(voice.quota?.remaining, 55);
    },
  );

  test(
    'preflight and subsequent clips reuse a single authenticated client',
    () async {
      await login();
      await voice.consent();
      int clients = 0, gets = 0, posts = 0;
      await http.runWithClient(
        () async {
          await Future.wait([
            voice.refreshQuota(prepare: true),
            voice.refreshQuota(prepare: true),
          ]);
          await voice.refreshQuota(prepare: true);
          await voice.transcribe(audio, requestId: rid);
          await voice.transcribe(
            audio,
            requestId: '00000000000000000000000000000002',
          );
          voice.interrupt();
        },
        () {
          clients++;
          return MockClient((r) async {
            if (r.method == 'GET') {
              gets++;
              expect(r.headers['X-Voice-Prepare'], '1');
              return json(quota);
            }
            posts++;
            return json({'text': 'ok', 'quota': quota});
          });
        },
      );
      expect([clients, gets, posts], [1, 1, 2]);
    },
  );

  test('expired receipts, auth failures and upstream failures do not start another job', () async {
    await login();
    await voice.consent();
    for (final (status, code) in [
      (401, 'unauthorized'),
      (403, 'forbidden'),
      (409, 'completed'),
      (422, 'no_speech'),
      (502, 'upstream'),
      (503, 'unavailable'),
    ]) {
      var posts = 0;
      await expectLater(
        voice.transcribe(
          audio,
          requestId: rid,
          httpClient: MockClient((r) async {
            posts++;
            return json({'code': code}, status);
          }),
        ),
        throwsA(isA<VoiceError>()),
      );
      expect(posts, 1);
    }
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../l10n/app_strings.dart';
import 'native_bridge.dart';
import 'voice_terms.dart';
import 'voice_transfer.dart';
import 'cloud_account_service.dart';
import 'e2ee_service.dart';

class VoiceError implements Exception {
  const VoiceError(this.message, {this.retry = false});
  final String message;
  final bool retry;
  @override
  String toString() => message;
}

class VoiceQuota {
  VoiceQuota.fromJson(Map<String, dynamic> j)
    : enabled = j['enabled'] == true,
      remaining = j['remainingSeconds'] as int,
      limit = j['limitSeconds'] as int;
  final bool enabled;
  final int remaining;
  final int limit;
}

class VoiceService extends ChangeNotifier {
  VoiceService._();
  static final VoiceService instance = VoiceService._();

  static const defaultApiUrl =
      'https://api.siliconflow.cn/v1/audio/transcriptions';
  static const defaultModel = 'FunAudioLLM/SenseVoiceSmall';

  static const _kApiUrl = 'meshdesk_voice_api_url_v1';
  static const _kModel = 'meshdesk_voice_model_v1';
  static const _kApiKey = 'meshdesk_voice_api_key_v1';
  static const _kAutoSend = 'meshdesk_voice_auto_send_v1';
  static const _kTtsEnabled = 'meshdesk_voice_tts_enabled_v1';
  static const _kTtsHeadsetOnly = 'meshdesk_voice_tts_headset_only_v1';
  static const _kSpeechRate = 'meshdesk_voice_speech_rate_v1';
  static const _kContinuousLoop = 'meshdesk_voice_continuous_loop_v1';

  String _apiUrl = defaultApiUrl;
  String _model = defaultModel;
  String _apiKey = '';
  bool _autoSend = false;
  bool _ttsEnabled = true;
  bool _ttsHeadsetOnly = true;
  double _speechRate = 1.0;
  bool _continuousLoop = false;
  String? _speakingMessageId;
  Timer? _speakWatchTimer;
  final ValueNotifier<int> loopListenTick = ValueNotifier<int>(0);

  String get apiUrl => _apiUrl;
  String get model => _model;
  String get apiKey => _apiKey;
  bool get autoSend => _autoSend;
  bool get ttsEnabled => _ttsEnabled;
  bool get ttsHeadsetOnly => _ttsHeadsetOnly;
  double get speechRate => _speechRate;
  bool get continuousLoop => _continuousLoop;
  bool get loopEnabled => continuousLoop && _autoSend && _ttsEnabled;
  bool shouldSend({
    required bool edit,
    required bool hasDraft,
    required bool hasAttachment,
  }) => _autoSend && !edit && !hasDraft && !hasAttachment;
  String? get speakingMessageId => _speakingMessageId;
  static const _kCustom = 'meshdesk_voice_custom_v2';
  final _account = CloudAccountService.instance;
  bool _custom = false;
  bool get custom => _custom;
  bool get isConfigured => _custom ? _apiKey.isNotEmpty : _account.isLoggedIn;
  bool get loggedIn => _account.isLoggedIn;
  bool get canRecord =>
      isConfigured &&
      !needsConsent &&
      (_custom || (quota?.enabled == true && (quota?.remaining ?? 0) > 0));
  bool secureStoreFailed = false;
  VoiceQuota? quota;
  http.Client? _warm;
  bool _acceptsGzip = false;
  DateTime? _lastQuota;
  Future<void>? _quotaCheck;
  int _quotaRevision = 0;

  // Hand the preflight connection to the next upload. Never share clients
  // with custom endpoints, another account or another chat.
  http.Client takeClient() {
    final ready = _warm;
    _warm = null;
    return ready ?? http.Client();
  }

  void releaseClient(http.Client client) {
    if (_custom) {
      client.close();
      return;
    }
    _warm?.close();
    _warm = client;
  }

  void _dropConnection() {
    _warm?.close();
    _warm = null;
    _lastQuota = null;
    _acceptsGzip = false;
    _quotaCheck = null;
    _quotaRevision++;
  }

  int _configRevision = 0;
  int _lastAccount = -1;
  String get scope =>
      '$_configRevision/${_account.generation}/${_account.user?['id']}';
  String get _consentKey => 'voice_consent_v1_${_account.user?['id']}';
  bool _consented = false;
  bool get needsConsent => !_custom && !_consented;
  String? _target;
  String? get target => _target;
  String? _loopTarget;
  int _playback = 0;
  final interruptions = ValueNotifier<int>(0);

  void focus(String? next) {
    if (_target == next) return;
    _target = next;
    interrupt();
  }

  void interrupt() {
    _dropConnection();
    _loopTarget = null;
    interruptions.value++;
    unawaited(stopSpeaking());
  }

  void armLoop(String destination) {
    if (destination == _target && loopEnabled) {
      _loopTarget = destination;
    }
  }

  void _accountChanged() {
    if (_lastAccount == _account.generation) return;
    _lastAccount = _account.generation;
    _consented = false;
    quota = null;
    interrupt();
    notifyListeners();
  }

  Future<bool> hasConsent() async {
    if (_custom) return true;
    final before = scope;
    final prefs = await SharedPreferences.getInstance();
    if (!loggedIn || scope != before) return false;
    return _consented = prefs.getBool(_consentKey) == true;
  }

  Future<void> consent() async {
    final before = scope;
    final prefs = await SharedPreferences.getInstance();
    if (!loggedIn || scope != before) return;
    _consented = true;
    await prefs.setBool(_consentKey, true);
  }

  // Refresh an idle connection while the microphone is recording. Never
  // delay capture or discard a usable balance if this optional warmup fails.
  Future<void> warmDuringRecording() {
    if (_custom || !canRecord) return Future.value();
    return _refreshQuota(prepare: true, bestEffort: true);
  }

  Future<void> refreshQuota({bool prepare = false}) =>
      _refreshQuota(prepare: prepare, bestEffort: false);

  Future<void> _refreshQuota({
    required bool prepare,
    required bool bestEffort,
  }) {
    if (!loggedIn || _custom) return Future.value();
    if (prepare &&
        canRecord &&
        _warm != null &&
        _lastQuota != null &&
        DateTime.now().difference(_lastQuota!).inSeconds.abs() < 15) {
      return Future.value();
    }
    if (_quotaCheck != null) return _quotaCheck!;
    final revision = ++_quotaRevision;
    final before = scope;
    final client = takeClient();
    bool active() => revision == _quotaRevision && scope == before && loggedIn;
    final transfer = VoiceTransfer(_account, client, active);
    return _quotaCheck = () async {
      VoiceQuota? fresh;
      try {
        final r = await transfer.quota(prepare: prepare && !needsConsent);
        if (r.statusCode == 200) {
          fresh = VoiceQuota.fromJson(jsonDecode(utf8.decode(r.bodyBytes)));
          if (active()) {
            _acceptsGzip = r.headers['x-voice-accept-encoding'] == 'gzip';
          }
        }
      } catch (_) {
        // Temporary connectivity problems must not invalidate account login.
      } finally {
        if (active() && fresh != null && prepare) {
          releaseClient(client);
          _lastQuota = DateTime.now();
        } else {
          client.close();
        }
        if (active()) {
          _quotaCheck = null;
          if (!bestEffort || fresh != null) {
            quota = fresh;
            notifyListeners();
          }
        }
      }
    }();
  }

  Future<void> load() async {
    _dropConnection();
    final prefs = await SharedPreferences.getInstance();
    _apiUrl = _nonEmptyOr(prefs.getString(_kApiUrl), defaultApiUrl);
    _model = _nonEmptyOr(prefs.getString(_kModel), defaultModel);
    final legacy = (prefs.getString(_kApiKey) ?? '').trim();
    _apiKey = '';
    secureStoreFailed = false;
    try {
      _apiKey = await NativeBridge.readVoiceKey();
      if (legacy.isNotEmpty && _apiKey.isEmpty) {
        if (!await NativeBridge.writeVoiceKey(legacy)) {
          throw StateError('storage');
        }
        _apiKey = legacy;
      }
      if (legacy.isNotEmpty) await prefs.remove(_kApiKey);
    } catch (_) {
      secureStoreFailed = true;
    }
    // Keep existing custom users on their chosen provider. New accounts use MeshDesk.
    _custom =
        prefs.getBool(_kCustom) ?? (_apiKey.isNotEmpty || legacy.isNotEmpty);
    _autoSend = prefs.getBool(_kAutoSend) ?? false;
    _ttsEnabled = prefs.getBool(_kTtsEnabled) ?? true;
    _ttsHeadsetOnly = prefs.getBool(_kTtsHeadsetOnly) ?? true;
    _speechRate = (prefs.getDouble(_kSpeechRate) ?? 1.0).clamp(0.8, 1.75);
    _continuousLoop = prefs.getBool(_kContinuousLoop) ?? false;
    _lastAccount = _account.generation;
    _account.removeListener(_accountChanged);
    _account.addListener(_accountChanged);
    NativeBridge.headsetDisconnected.removeListener(interrupt);
    NativeBridge.headsetDisconnected.addListener(interrupt);
    quota = null;
    _consented = false;
    _configRevision++;
    notifyListeners();
  }

  static bool allowedEndpoint(String raw) {
    final uri = Uri.tryParse(raw);
    return uri != null &&
        uri.scheme == 'https' &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty &&
        !uri.hasFragment;
  }

  Future<void> saveConfig({
    String? apiUrl,
    String? model,
    String? apiKey,
    bool? custom,
    bool? autoSend,
    bool? ttsEnabled,
    bool? ttsHeadsetOnly,
    double? speechRate,
    bool? continuousLoop,
  }) async {
    final endpoint = apiUrl == null
        ? _apiUrl
        : _nonEmptyOr(apiUrl, defaultApiUrl);
    final key = apiKey?.trim() ?? _apiKey;
    final next = custom ?? (apiKey != null ? key.isNotEmpty : _custom);
    if (next && (apiUrl != null || apiKey != null || custom == true)) {
      if (!allowedEndpoint(endpoint) || key.isEmpty) {
        throw VoiceError(
          S.t('请填写 HTTPS 接口和密钥', 'Enter an HTTPS endpoint and key'),
        );
      }
    }
    final prefs = await SharedPreferences.getInstance();
    if (apiKey != null) {
      try {
        if (!await NativeBridge.writeVoiceKey(key)) throw StateError('storage');
        await prefs.remove(_kApiKey);
        secureStoreFailed = false;
      } catch (_) {
        secureStoreFailed = true;
        throw VoiceError(S.t('无法安全保存密钥', 'Secure storage unavailable'));
      }
    }
    if (apiUrl != null || apiKey != null || model != null || custom != null) {
      _configRevision++;
      _dropConnection();
      _consented = false;
      quota = null;
      _apiUrl = endpoint;
      _apiKey = key;
      _custom = next;
      if (model != null) _model = _nonEmptyOr(model, defaultModel);
      await prefs.setBool(_kCustom, _custom);
      await prefs.setString(_kApiUrl, _apiUrl);
      await prefs.setString(_kModel, _model);
    }
    if (autoSend != null) _autoSend = autoSend;
    if (ttsEnabled != null) _ttsEnabled = ttsEnabled;
    if (ttsHeadsetOnly != null) _ttsHeadsetOnly = ttsHeadsetOnly;
    if (speechRate != null) _speechRate = speechRate.clamp(0.8, 1.75);
    if (continuousLoop != null) _continuousLoop = continuousLoop;
    if (autoSend == false || ttsEnabled == false) _continuousLoop = false;
    if (speechRate == null) interrupt();
    notifyListeners();
    await prefs.setBool(_kAutoSend, _autoSend);
    await prefs.setBool(_kTtsEnabled, _ttsEnabled);
    await prefs.setBool(_kTtsHeadsetOnly, _ttsHeadsetOnly);
    await prefs.setDouble(_kSpeechRate, _speechRate);
    await prefs.setBool(_kContinuousLoop, _continuousLoop);
  }

  static String _nonEmptyOr(String? value, String fallback) {
    final s = (value ?? '').trim();
    return s.isEmpty ? fallback : s;
  }

  static Future<Uint8List> takeRecording(String path) async {
    final file = File(path);
    try {
      return await file.readAsBytes();
    } finally {
      await discardRecording(path);
    }
  }

  static Future<void> discardRecording(String path) async {
    try {
      await File(path).delete();
    } on FileSystemException {
      /* Already removed. */
    }
  }

  Future<String> transcribeFile(String path, {http.Client? httpClient}) async {
    final before = scope;
    final bytes = await takeRecording(path);
    if (scope != before) throw VoiceError(S.t('账号已切换', 'Account changed'));
    return transcribe(
      bytes,
      requestId: E2eeService.randomHex(16),
      httpClient: httpClient,
    );
  }

  Future<String> transcribe(
    Uint8List wav, {
    required String requestId,
    http.Client? httpClient,
    void Function()? onReview,
    bool Function()? stillActive,
  }) async {
    final before = scope;
    final generation = interruptions.value;
    bool active() =>
        generation == interruptions.value &&
        scope == before &&
        (stillActive?.call() ?? true);
    if (!isConfigured || needsConsent) {
      throw VoiceError(S.t('请先登录并确认语音服务', 'Sign in and confirm voice service'));
    }
    final client = httpClient ?? takeClient();
    var reusable = false;
    try {
      final http.Response response;
      if (_custom) {
        if (!allowedEndpoint(_apiUrl)) {
          throw VoiceError(S.t('自定义接口需要 HTTPS', 'HTTPS required'));
        }
        final req = http.MultipartRequest('POST', Uri.parse(_apiUrl))
          ..followRedirects = false
          ..headers['Authorization'] = 'Bearer $_apiKey'
          ..fields['model'] = _model
          ..files.add(
            http.MultipartFile.fromBytes('file', wav, filename: 'speech.wav'),
          );
        response = await client
            .send(req)
            .then(http.Response.fromStream)
            .timeout(const Duration(seconds: 45));
      } else {
        response = await VoiceTransfer(_account, client, active).send(
          wav,
          requestId,
          allowGzip: _acceptsGzip,
          onRecovery: () {
            onReview?.call();
          },
        );
      }
      if (!active()) {
        throw VoiceError(S.t('账号或会话已切换', 'Account or chat changed'));
      }
      Map<String, dynamic> data = {};
      try {
        final parsed = jsonDecode(utf8.decode(response.bodyBytes));
        if (parsed is Map<String, dynamic>) data = parsed;
      } on FormatException {
        /* Never render upstream HTML or raw errors. */
      }
      if (!_custom && data['quota'] is Map<String, dynamic>) {
        _quotaRevision++;
        _quotaCheck = null;
        _lastQuota = DateTime.now();
        quota = VoiceQuota.fromJson(data['quota']);
        notifyListeners();
      }
      final status = response.statusCode;
      if (status == 401 || status == 403) {
        throw VoiceError(
          _custom
              ? S.t('请检查自定义语音密钥', 'Check your custom key')
              : S.t('请重新登录账号', 'Please sign in again'),
        );
      }
      if (data['code'] == 'quota_exceeded') {
        throw VoiceError(
          S.t('今日剩余额度不足，请查看语音设置', 'Not enough voice time left today'),
        );
      }
      if (data['code'] == 'completed') {
        throw VoiceError(
          S.t(
            '本次转写已计入用量，结果已过期',
            'Transcription already charged. Result expired.',
          ),
        );
      }
      if (data['code'] == 'no_speech') {
        throw VoiceError(S.t('未识别到有效语音', 'No speech detected'));
      }
      if (data['code'] == 'unavailable' || status == 404) {
        if (!_custom) {
          _quotaRevision++;
          quota = null;
          notifyListeners();
        }
        throw VoiceError(S.t('语音服务暂未开放', 'Voice service unavailable'));
      }
      if (status != 200 || data['text'] is! String) {
        throw VoiceError(
          S.t('语音识别暂时失败', 'Transcription failed'),
          retry:
              status >= 500 ||
              status == 429 ||
              status == 409 ||
              status == 202 ||
              status == 408,
        );
      }
      final text = (data['text'] as String).trim();
      if (_custom) return text;
      final normalized = VoiceTerms.normalize(text);
      if (normalized != text) onReview?.call();
      reusable = true;
      return normalized;
    } on VoiceError {
      rethrow;
    } catch (_) {
      throw VoiceError(
        S.t('语音连接中断', 'Voice connection interrupted'),
        retry: true,
      );
    } finally {
      if (httpClient == null) {
        if (reusable && active()) {
          releaseClient(client);
        } else {
          client.close();
        }
      }
    }
  }

  Future<void> speakReplyIfEligible(
    String rawMarkdown, {
    required String destination,
    bool hadError = false,
  }) async {
    if (!_ttsEnabled || destination != _target || recording) return;
    final turn = _playback;
    final loop = _loopTarget == destination && !hadError && loopEnabled;
    _loopTarget = null;
    if (_ttsHeadsetOnly && !await NativeBridge.isHeadsetAudioConnected()) {
      return;
    }
    if (turn != _playback || _target != destination || recording) return;
    final summary = hadError
        ? S.t('任务执行遇到错误，请查看详情。', 'Task failed. Please check details.')
        : extractSpokenSummary(rawMarkdown);
    if (summary.isEmpty) return;
    await _play('__auto_reply__', summary, ++_playback, loop: loop);
  }

  bool recording = false;
  Future<TtsSpeakResult?> toggleSpeakMessage(
    String messageId,
    String rawMarkdown, {
    int maxChars = 260,
  }) async {
    if (_speakingMessageId == messageId) {
      await stopSpeaking();
      return null;
    }
    final summary = extractSpokenSummary(rawMarkdown, maxChars: maxChars);
    if (summary.isEmpty || recording) return null;
    return _play(messageId, summary, ++_playback);
  }

  Future<TtsSpeakResult?> _play(
    String id,
    String summary,
    int turn, {
    bool loop = false,
  }) async {
    _speakWatchTimer?.cancel();
    _speakingMessageId = id;
    notifyListeners();
    final res = await NativeBridge.speakText(
      summary,
      lang: detectSpeechLang(summary),
      rate: _speechRate,
    );
    if (turn != _playback) return null;
    if (!res.ok) {
      _speakingMessageId = null;
      notifyListeners();
      return res;
    }
    var ticks = 0;
    _speakWatchTimer = Timer.periodic(const Duration(milliseconds: 500), (
      timer,
    ) async {
      final speaking = await NativeBridge.isSpeaking();
      if (turn != _playback || !timer.isActive) return;
      ticks++;
      if (ticks >= 180) {
        await stopSpeaking();
        return;
      }
      if (speaking || ticks < 2) return;
      timer.cancel();
      _speakingMessageId = null;
      notifyListeners();
      if (loop &&
          loopEnabled &&
          !res.muted &&
          _target != null &&
          await NativeBridge.completedSpeech(res.speechId) &&
          (!_ttsHeadsetOnly || await NativeBridge.isHeadsetAudioConnected()) &&
          turn == _playback) {
        loopListenTick.value++;
      }
    });
    return res;
  }

  Future<void> stopSpeaking() async {
    final generation = ++_playback;
    _loopTarget = null;
    _speakWatchTimer?.cancel();
    _speakWatchTimer = null;
    await NativeBridge.stopSpeaking();
    if (generation == _playback && _speakingMessageId != null) {
      _speakingMessageId = null;
      notifyListeners();
    }
  }

  static String detectSpeechLang(String text) {
    final hasCjk = RegExp(r'[\u4e00-\u9fff]').hasMatch(text);
    return hasCjk ? 'zh' : 'en';
  }

  static String extractSpokenSummary(String markdown, {int maxChars = 120}) {
    var s = markdown.trim();
    if (s.isEmpty) return '';
    // Count and strip fenced code blocks so TTS never reads raw syntax aloud.
    final codeBlockRe = RegExp(r'```[\s\S]*?```', multiLine: true);
    final codeBlockCount = codeBlockRe.allMatches(s).length;
    s = s.replaceAll(codeBlockRe, ' ');
    // Replace markdown links [label](url) with label and strip raw/file URLs.
    s = s.replaceAllMapped(
      RegExp(r'\[([^\]]+)\]\([^\)]+\)'),
      (m) => m.group(1) ?? '',
    );
    s = s.replaceAll(RegExp(r'(?:https?|file)://\S+'), '');
    // Shorten noisy absolute Windows/Unix paths to basename for natural speech.
    s = s.replaceAllMapped(
      RegExp(r'(?:[A-Za-z]:\\|/(?:Users|home|var|etc|opt|apps)/)[^\s,，。；;]+'),
      (m) {
        final segs = (m.group(0) ?? '')
            .split(RegExp(r'[\\/]'))
            .where((e) => e.isNotEmpty)
            .toList();
        return segs.isEmpty ? '' : segs.last;
      },
    );
    s = s.replaceAll('`', '');
    // Drop table separator lines and heading/list markers.
    final lines = s
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !RegExp(r'^\|?[\s\-:|]+\|?$').hasMatch(l))
        .map(
          (l) => l.replaceFirst(
            RegExp(r'^(#{1,6}\s*|[-*+]\s+|\d+\.\s+|>\s*)'),
            '',
          ),
        )
        .map((l) => l.replaceAll(RegExp(r'[*~|]'), ''))
        .where((l) => l.trim().isNotEmpty)
        .toList();
    if (lines.isEmpty) {
      return codeBlockCount > 0
          ? S.t('已输出代码内容，请在屏幕查看。', 'Code output is ready on screen.')
          : '';
    }
    final joined = lines.join(' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    final sentences = joined
        .split(RegExp(r'(?<=[。！？])\s*|(?<=[.!?])(?:\s+|$)'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final out = StringBuffer();
    for (final sent in sentences) {
      if (out.isNotEmpty && out.length + sent.length > maxChars) break;
      if (out.isNotEmpty) out.write(' ');
      out.write(sent);
      if (out.length >= maxChars * 0.7) break;
    }
    final res = (out.isEmpty ? joined : out.toString()).trim();
    return _truncate(res, maxChars);
  }

  static String _truncate(String s, int maxLen) =>
      s.length <= maxLen ? s : '${s.substring(0, maxLen).trim()}…';
}

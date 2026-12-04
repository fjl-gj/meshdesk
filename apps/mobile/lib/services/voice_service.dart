import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/app_strings.dart';
import 'native_bridge.dart';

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
  String? get speakingMessageId => _speakingMessageId;
  bool get isConfigured => _apiKey.trim().isNotEmpty;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _apiUrl = _nonEmptyOr(prefs.getString(_kApiUrl), defaultApiUrl);
    _model = _nonEmptyOr(prefs.getString(_kModel), defaultModel);
    _apiKey = (prefs.getString(_kApiKey) ?? '').trim();
    _autoSend = prefs.getBool(_kAutoSend) ?? false;
    _ttsEnabled = prefs.getBool(_kTtsEnabled) ?? true;
    _ttsHeadsetOnly = prefs.getBool(_kTtsHeadsetOnly) ?? true;
    _speechRate = (prefs.getDouble(_kSpeechRate) ?? 1.0).clamp(0.8, 1.75);
    _continuousLoop = prefs.getBool(_kContinuousLoop) ?? false;
    notifyListeners();
  }

  Future<void> saveConfig({
    String? apiUrl,
    String? model,
    String? apiKey,
    bool? autoSend,
    bool? ttsEnabled,
    bool? ttsHeadsetOnly,
    double? speechRate,
    bool? continuousLoop,
  }) async {
    if (apiUrl != null) _apiUrl = _nonEmptyOr(apiUrl, defaultApiUrl);
    if (model != null) _model = _nonEmptyOr(model, defaultModel);
    if (apiKey != null) _apiKey = apiKey.trim();
    if (autoSend != null) _autoSend = autoSend;
    if (ttsEnabled != null) _ttsEnabled = ttsEnabled;
    if (ttsHeadsetOnly != null) _ttsHeadsetOnly = ttsHeadsetOnly;
    if (speechRate != null) _speechRate = speechRate.clamp(0.8, 1.75);
    if (continuousLoop != null) _continuousLoop = continuousLoop;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kApiUrl, _apiUrl);
    await prefs.setString(_kModel, _model);
    await prefs.setString(_kApiKey, _apiKey);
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

  Future<String> transcribeFile(
    String filePath, {
    http.Client? httpClient,
  }) async {
    final key = _apiKey.trim();
    if (key.isEmpty) {
      throw StateError(S.t(
        '请先在「设置 → 语音助手」填写 SiliconFlow API Key',
        'Please configure your SiliconFlow API Key in Settings → Voice Assistant',
      ));
    }
    final client = httpClient ?? http.Client();
    try {
      final uri = Uri.parse(_apiUrl);
      final req = http.MultipartRequest('POST', uri)
        ..headers['Authorization'] = 'Bearer $key'
        ..headers['Accept'] = 'application/json'
        ..fields['model'] = _model
        ..files.add(await http.MultipartFile.fromPath('file', filePath));
      final streamed = await client
          .send(req)
          .timeout(const Duration(seconds: 25));
      final body = await streamed.stream.bytesToString();
      if (streamed.statusCode == 401 || streamed.statusCode == 403) {
        throw StateError(S.t(
          '语音识别鉴权失败 (${streamed.statusCode})，请检查 API Key',
          'STT auth failed (${streamed.statusCode}), please check your API key',
        ));
      }
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        throw StateError('STT HTTP ${streamed.statusCode}: ${_truncate(body, 120)}');
      }
      final data = jsonDecode(body);
      if (data is Map && data['text'] is String) {
        return (data['text'] as String).trim();
      }
      throw StateError(S.t('语音识别返回格式异常', 'Unexpected STT response payload'));
    } finally {
      if (httpClient == null) client.close();
      try {
        final f = File(filePath);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  Future<void> speakReplyIfEligible(
    String rawMarkdown, {
    bool hadError = false,
  }) async {
    if (!_ttsEnabled && !_continuousLoop) return;
    if (_ttsHeadsetOnly && !_continuousLoop) {
      final connected = await NativeBridge.isHeadsetAudioConnected();
      if (!connected) return;
    }
    final summary = hadError
        ? S.t('任务执行遇到错误，请查看详情。', 'Task failed with an error. Please check details.')
        : extractSpokenSummary(rawMarkdown);
    if (summary.isEmpty) {
      if (_continuousLoop) loopListenTick.value++;
      return;
    }
    const autoId = '__auto_reply__';
    _speakWatchTimer?.cancel();
    _speakingMessageId = autoId;
    notifyListeners();
    final res = await NativeBridge.speakText(
      summary,
      lang: detectSpeechLang(summary),
      rate: _speechRate,
    );
    if (!res.ok) {
      _speakingMessageId = null;
      notifyListeners();
      return;
    }
    _startSpeakWatch(autoId, triggerLoopOnFinish: _continuousLoop);
  }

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
    if (summary.isEmpty) return null;
    _speakWatchTimer?.cancel();
    _speakingMessageId = messageId;
    notifyListeners();
    final res = await NativeBridge.speakText(
      summary,
      lang: detectSpeechLang(summary),
      rate: _speechRate,
    );
    if (!res.ok) {
      _speakingMessageId = null;
      notifyListeners();
      return res;
    }
    _startSpeakWatch(messageId);
    return res;
  }

  Future<void> stopSpeaking() async {
    _speakWatchTimer?.cancel();
    _speakWatchTimer = null;
    await NativeBridge.stopSpeaking();
    if (_speakingMessageId != null) {
      _speakingMessageId = null;
      notifyListeners();
    }
  }

  void _startSpeakWatch(String messageId, {bool triggerLoopOnFinish = false}) {
    _speakWatchTimer?.cancel();
    var ticks = 0;
    _speakWatchTimer = Timer.periodic(const Duration(milliseconds: 500), (t) async {
      ticks++;
      if (_speakingMessageId != messageId) {
        t.cancel();
        return;
      }
      final active = await NativeBridge.isSpeaking();
      if (!active && ticks >= 2) {
        t.cancel();
        if (_speakingMessageId == messageId) {
          _speakingMessageId = null;
          notifyListeners();
          if (triggerLoopOnFinish && _continuousLoop) {
            loopListenTick.value++;
          }
        }
      }
    });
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
    s = s.replaceAllMapped(RegExp(r'\[([^\]]+)\]\([^\)]+\)'), (m) => m.group(1) ?? '');
    s = s.replaceAll(RegExp(r'(?:https?|file)://\S+'), '');
    // Shorten noisy absolute Windows/Unix paths to basename for natural speech.
    s = s.replaceAllMapped(
      RegExp(r'(?:[A-Za-z]:\\|/(?:Users|home|var|etc|opt|apps)/)[^\s,，。；;]+'),
      (m) {
        final segs = (m.group(0) ?? '').split(RegExp(r'[\\/]')).where((e) => e.isNotEmpty).toList();
        return segs.isEmpty ? '' : segs.last;
      },
    );
    s = s.replaceAll('`', '');
    // Drop table separator lines and heading/list markers.
    final lines = s
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !RegExp(r'^\|?[\s\-:|]+\|?$').hasMatch(l))
        .map((l) => l.replaceFirst(RegExp(r'^(#{1,6}\s*|[-*+]\s+|\d+\.\s+|>\s*)'), ''))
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

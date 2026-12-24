import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../services/cloud_account_service.dart';
import '../services/e2ee_service.dart';
import '../screens/voice_settings_screen.dart';
import 'cloud_auth_sheet.dart';

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import '../services/native_bridge.dart';
import '../services/voice_service.dart';
import 'voice_recording_overlay.dart';

class VoiceHoldToTalkBar extends StatefulWidget {
  const VoiceHoldToTalkBar({
    super.key,
    required this.disabled,
    required this.destination,
    required this.onTranscribed,
    this.onTranscribedForEdit,
    required this.onError,
    this.height = 44,
    this.autoListen = false,
  });

  final String destination;
  final bool disabled;
  final ValueChanged<String> onTranscribed;
  final ValueChanged<String>? onTranscribedForEdit;
  final ValueChanged<String> onError;
  final double height;
  final bool autoListen;

  @override
  State<VoiceHoldToTalkBar> createState() => _VoiceHoldToTalkBarState();
}

class _VoiceHoldToTalkBarState extends State<VoiceHoldToTalkBar> {
  static Object? _micOwner;
  String _scope = '';
  http.Client? _client;
  Uint8List? _retryBytes;
  Timer? _retryExpiry;
  String _requestId = '';
  bool _visible() =>
      mounted &&
      ModalRoute.of(context)?.isCurrent == true &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
      VoiceService.instance.target == widget.destination;
  bool _current(int seq) =>
      mounted &&
      seq == _sessionSeq &&
      _scope == VoiceService.instance.scope &&
      _visible();

  void _clearRetry() {
    _retryExpiry?.cancel();
    _retryBytes = null;
  }

  void _releaseMic() {
    if (identical(_micOwner, this)) {
      _micOwner = null;
      VoiceService.instance.recording = false;
    }
  }

  void _interrupt() {
    _sessionSeq++;
    _autoListenTimer?.cancel();
    _removeOverlay();
    _stopTimers();
    _clearRetry();
    _client?.close();
    _client = null;
    _activePointerId = null;
    _pendingFinishAction = null;
    if (identical(_micOwner, this)) {
      unawaited(NativeBridge.cancelRecording());
      _releaseMic();
    }
    final rebuild = _recording || _starting || _transcribing;
    _recording = _starting = _handsFree = _transcribing = false;
    if (mounted && rebuild) {
      scheduleMicrotask(() {
        if (mounted) setState(() {});
      });
    }
  }

  bool _recording = false;
  bool _starting = false;
  bool _handsFree = false;
  bool _transcribing = false;
  int _seconds = 0;
  double _level = 0.0;
  int _waveTick = 0;
  int _sessionSeq = 0;
  int? _activePointerId;
  Offset _pressStartPos = Offset.zero;
  VoiceReleaseAction _dragAction = VoiceReleaseAction.send;
  VoiceReleaseAction? _pendingFinishAction;

  Timer? _secTimer;
  Timer? _levelTimer;
  Timer? _autoListenTimer;
  OverlayEntry? _overlayEntry;
  final ValueNotifier<VoiceOverlayState> _overlayState =
      ValueNotifier<VoiceOverlayState>(const VoiceOverlayState());

  @override
  void initState() {
    super.initState();
    VoiceService.instance.interruptions.addListener(_interrupt);
    VoiceService.instance.loopListenTick.addListener(_onLoopListenTick);
  }

  void _onLoopListenTick() {
    if (!_visible() ||
        !widget.autoListen ||
        widget.disabled ||
        _recording ||
        _starting ||
        _transcribing) {
      return;
    }
    _autoListenTimer?.cancel();
    final voice = VoiceService.instance;
    final generation = voice.interruptions.value;
    _autoListenTimer = Timer(const Duration(milliseconds: 380), () async {
      if (!_visible() || !voice.loopEnabled) return;
      if (voice.ttsHeadsetOnly &&
          !await NativeBridge.isHeadsetAudioConnected()) {
        return;
      }
      if (!_visible() ||
          generation != voice.interruptions.value ||
          !voice.loopEnabled ||
          !voice.canRecord ||
          voice.speakingMessageId != null ||
          !widget.autoListen ||
          widget.disabled ||
          _recording ||
          _starting ||
          _transcribing) {
        return;
      }
      unawaited(_beginRecording(handsFree: true));
    });
  }

  @override
  void dispose() {
    VoiceService.instance.loopListenTick.removeListener(_onLoopListenTick);
    VoiceService.instance.interruptions.removeListener(_interrupt);
    _interrupt();
    _overlayState.dispose();
    super.dispose();
  }

  void _showOverlay() {
    _removeOverlay();
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;
    _overlayState.value = VoiceOverlayState(
      seconds: _seconds,
      level: _level,
      waveTick: _waveTick,
      action: _dragAction,
      autoSend: VoiceService.instance.autoSend,
    );
    _overlayEntry = OverlayEntry(
      builder: (_) => VoiceRecordingOverlay(stateListenable: _overlayState),
    );
    overlay.insert(_overlayEntry!);
  }

  void _syncOverlay() {
    if (_overlayEntry == null) return;
    _overlayState.value = VoiceOverlayState(
      seconds: _seconds,
      level: _level,
      waveTick: _waveTick,
      action: _dragAction,
      autoSend: VoiceService.instance.autoSend,
    );
  }

  void _removeOverlay() {
    _overlayEntry?.remove();
    _overlayEntry = null;
  }

  void _stopTimers() {
    _secTimer?.cancel();
    _secTimer = null;
    _levelTimer?.cancel();
    _levelTimer = null;
  }

  Future<bool> _beginRecording({required bool handsFree}) async {
    if (!_visible() ||
        widget.disabled ||
        _transcribing ||
        _recording ||
        _starting ||
        _micOwner != null) {
      return false;
    }
    final voice = VoiceService.instance;
    if (!voice.canRecord) {
      await prepareVoice(context);
      return false;
    }
    _clearRetry();
    _scope = voice.scope;
    final seq = ++_sessionSeq;
    _micOwner = this;
    voice.recording = true;
    _starting = true;
    _pendingFinishAction = null;
    _handsFree = handsFree;
    _seconds = 0;
    _level = 0;
    _waveTick = 0;
    _dragAction = VoiceReleaseAction.send;
    AppPreferences.instance.hapticMedium();
    if (!handsFree) _showOverlay();
    setState(() {});
    try {
      await voice.stopSpeaking();
      if (!_current(seq)) return false;
      final granted = await NativeBridge.requestAudioPermission();
      if (!_current(seq)) return false;
      if (!granted) {
        widget.onError(
          S.t('需要麦克风权限才能语音输入', 'Microphone permission is required'),
        );
        return false;
      }
      if (_pendingFinishAction != null && !handsFree) return false;
      if (!await NativeBridge.startRecording()) throw StateError('recording');
      if (!_current(seq)) return false;
      _starting = false;
      _recording = true;
      unawaited(voice.warmDuringRecording());
      _startTimers();
      setState(() {});
      final pending = _pendingFinishAction;
      if (pending != null) {
        _pendingFinishAction = null;
        unawaited(_finishRecording(action: pending));
      }
      return true;
    } catch (_) {
      if (_current(seq)) {
        widget.onError(S.t('启动录音失败，请检查麦克风', 'Could not start microphone'));
      }
      return false;
    } finally {
      if (seq == _sessionSeq && _starting) _interrupt();
    }
  }

  void _startTimers() {
    _stopTimers();
    _secTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || !_recording) return;
      _seconds++;
      if (_handsFree) {
        setState(() {});
      } else {
        _syncOverlay();
      }
      if (_seconds >= 118) {
        unawaited(
          _finishRecording(
            action: _dragAction == VoiceReleaseAction.cancel
                ? _dragAction
                : VoiceReleaseAction.editText,
          ),
        );
      }
    });
    _levelTimer = Timer.periodic(const Duration(milliseconds: 55), (_) async {
      if (!mounted || !_recording) return;
      final raw = await NativeBridge.getRecordingLevel();
      if (!mounted || !_recording) return;
      _level = (_level * 0.42 + raw * 0.58).clamp(0.0, 1.0);
      _waveTick++;
      if (_handsFree) {
        setState(() {});
      } else {
        _syncOverlay();
      }
    });
  }

  void _onPointerDown(PointerDownEvent e) {
    if (widget.disabled || _transcribing || _recording || _starting) return;
    _activePointerId = e.pointer;
    _pressStartPos = e.position;
    unawaited(_beginRecording(handsFree: false));
  }

  void _onPointerMove(PointerMoveEvent e) {
    if (e.pointer != _activePointerId || _handsFree) return;
    if (!_recording && !_starting) return;
    final next = resolveVoiceDragAction(
      e.position - _pressStartPos,
      previous: _dragAction,
    );
    if (next != _dragAction) {
      _dragAction = next;
      if (next == VoiceReleaseAction.cancel) {
        AppPreferences.instance.hapticMedium();
      } else {
        AppPreferences.instance.hapticSelection();
      }
      _syncOverlay();
    }
  }

  void _onPointerEnd(int pointerId, {required bool cancelled}) {
    if (pointerId != _activePointerId) return;
    _activePointerId = null;
    if (_handsFree) return;
    final action = cancelled ? VoiceReleaseAction.cancel : _dragAction;
    _removeOverlay();
    if (action == VoiceReleaseAction.cancel) {
      _interrupt();
      return;
    }
    if (_starting) {
      _pendingFinishAction = action;
      return;
    }
    if (_recording) {
      unawaited(_finishRecording(action: action));
    }
  }

  Future<void> _finishRecording({required VoiceReleaseAction action}) async {
    if (!_recording) return;
    if (action == VoiceReleaseAction.cancel) {
      _interrupt();
      return;
    }
    final seq = _sessionSeq;
    _stopTimers();
    _removeOverlay();
    setState(() {
      _recording = false;
      _handsFree = false;
      _transcribing = true;
      _dragAction = VoiceReleaseAction.send;
      _level = 0;
    });
    try {
      final rec = await NativeBridge.stopRecording();
      if (seq == _sessionSeq) _releaseMic();
      if (rec == null) {
        if (_current(seq)) widget.onError(S.t('说话时间太短', 'Recording too short'));
        return;
      }
      if (!_current(seq) || rec.durationMs < 320 || rec.peakLevel < 0.012) {
        await VoiceService.discardRecording(rec.path);
        if (_current(seq)) {
          widget.onError(
            rec.durationMs < 320
                ? S.t('说话时间太短', 'Recording too short')
                : S.t('未检测到人声，请靠近麦克风', 'No voice detected'),
          );
        }
        return;
      }
      final bytes = await VoiceService.takeRecording(rec.path);
      if (!_current(seq)) return;
      _retryBytes = bytes;
      _requestId = E2eeService.randomHex(16);
      await _recognize(seq, action);
    } catch (_) {
      if (_current(seq)) {
        widget.onError(
          S.t('录音处理失败，请重试', 'Recording failed. Please try again.'),
        );
      }
    } finally {
      if (seq == _sessionSeq) {
        _releaseMic();
        if (mounted && _transcribing) setState(() => _transcribing = false);
      }
    }
  }

  Future<void> _recognize(int seq, VoiceReleaseAction action) async {
    if (!_current(seq) || _retryBytes == null || _client != null) return;
    _retryExpiry?.cancel();
    final voice = VoiceService.instance;
    var review = action == VoiceReleaseAction.editText;
    var reuse = false;
    final client = _client = voice.takeClient();
    setState(() => _transcribing = true);
    try {
      final text = await voice.transcribe(
        _retryBytes!,
        requestId: _requestId,
        httpClient: client,
        onReview: () => review = true,
        stillActive: () => _current(seq),
      );
      if (!_current(seq)) return;
      _clearRetry();
      reuse = true;
      if (text.isEmpty) {
        widget.onError(S.t('未识别到有效语音', 'No speech detected'));
      } else {
        AppPreferences.instance.hapticLight();
        if (review && widget.onTranscribedForEdit != null) {
          widget.onTranscribedForEdit!(text);
        } else {
          widget.onTranscribed(text);
        }
      }
    } on VoiceError catch (e) {
      if (!mounted || !_current(seq)) return;
      if (!e.retry) {
        _clearRetry();
        widget.onError(e.message);
        return;
      }
      _retryExpiry = Timer(const Duration(seconds: 90), _clearRetry);
      ScaffoldMessenger.of(context)
          .showSnackBar(
            SnackBar(
              duration: const Duration(seconds: 12),
              content: Text(e.message),
              action: SnackBarAction(
                label: S.t('重试', 'Retry'),
                onPressed: () {
                  // A delayed retry always opens a draft, never executes a command.
                  if (_current(seq)) {
                    unawaited(_recognize(seq, VoiceReleaseAction.editText));
                  }
                },
              ),
            ),
          )
          .closed
          .then((reason) {
            if (reason != SnackBarClosedReason.action &&
                seq == _sessionSeq &&
                _client == null) {
              _clearRetry();
            }
          });
    } finally {
      if (identical(_client, client)) {
        _client = null;
        if (reuse && _current(seq)) {
          voice.releaseClient(client);
        } else {
          client.close();
        }
      }
      if (mounted && seq == _sessionSeq) setState(() => _transcribing = false);
    }
  }

  String _fmtSec(int s) {
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final r = (s % 60).toString().padLeft(2, '0');
    return '$m:$r';
  }

  Widget _buildWaveBars(Color color) {
    const count = 7;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < count; i++) ...[
          if (i > 0) const SizedBox(width: 2.5),
          AnimatedContainer(
            duration: const Duration(milliseconds: 55),
            width: 3,
            height:
                6 +
                14 *
                    (_level *
                            (0.55 +
                                0.45 *
                                    math
                                        .sin((_waveTick * 0.8) + i * 0.9)
                                        .abs()))
                        .clamp(0.10, 1.0),
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (_recording && _handsFree) {
      return Container(
        height: widget.height,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: p.brandStart.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(widget.height / 2),
          border: Border.all(color: p.brandStart, width: 1.2),
        ),
        child: Row(
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => _finishRecording(action: VoiceReleaseAction.cancel),
              child: Container(
                height: widget.height - 8,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: p.danger.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  S.t('取消', 'Cancel'),
                  style: TextStyle(
                    color: p.danger,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _buildWaveBars(p.brandStart),
                  const SizedBox(width: 8),
                  Text(
                    _fmtSec(_seconds),
                    style: TextStyle(
                      color: p.brandStart,
                      fontSize: 12,
                      fontFamily: AppTheme.monoFamily,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: () => _finishRecording(action: VoiceReleaseAction.send),
              child: Container(
                height: widget.height - 8,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: p.brandStart,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  S.t('完成', 'Done'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final pressed = (_recording || _starting) && !_handsFree;
    final label = _transcribing
        ? S.t('正在转写语音...', 'Transcribing...')
        : pressed
        ? (VoiceService.instance.autoSend
              ? S.t('松开 发送', 'Release to send')
              : S.t('松开 转文字', 'Release to transcribe'))
        : S.t('按住 说话', 'Hold to Talk');

    return Row(
      children: [
        Expanded(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onVerticalDragStart: (_) {},
            onHorizontalDragStart: (_) {},
            child: Listener(
              behavior: HitTestBehavior.opaque,
              onPointerDown: _onPointerDown,
              onPointerMove: _onPointerMove,
              onPointerUp: (e) => _onPointerEnd(e.pointer, cancelled: false),
              onPointerCancel: (e) => _onPointerEnd(e.pointer, cancelled: true),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 90),
                height: widget.height,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                decoration: BoxDecoration(
                  color: pressed
                      ? p.textPrimary.withValues(alpha: 0.12)
                      : p.surface.withValues(alpha: 0.90),
                  borderRadius: BorderRadius.circular(widget.height / 2),
                  border: Border.all(
                    color: pressed
                        ? p.brandStart
                        : p.border.withValues(alpha: 0.78),
                    width: pressed ? 1.25 : 1,
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (_transcribing) ...[
                      SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: p.brandStart,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: pressed ? p.brandStart : p.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 5),
        Tooltip(
          message: S.t('免提自由说', 'Hands-free talk'),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: (widget.disabled || _transcribing || _recording || _starting)
                ? null
                : () => unawaited(_beginRecording(handsFree: true)),
            child: Container(
              width: widget.height,
              height: widget.height,
              decoration: BoxDecoration(
                color: p.surface.withValues(alpha: 0.85),
                shape: BoxShape.circle,
                border: Border.all(color: p.border.withValues(alpha: 0.72)),
              ),
              alignment: Alignment.center,
              child: Icon(
                LucideIcons.audioLines,
                size: 16,
                color: p.textSecondary,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

Future<bool> prepareVoice(BuildContext context) async {
  final svc = VoiceService.instance;
  if (svc.custom) {
    if (svc.isConfigured) return true;
    await Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const VoiceSettingsScreen()));
    return false;
  }
  final account = CloudAccountService.instance;
  await account.ensureLoaded();
  if (!context.mounted) return false;
  if (!account.isLoggedIn) {
    if (account.retryPending && account.hasSession) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(S.t('请恢复网络后重试', 'Reconnect and try again'))),
      );
      return false;
    }
    if (!await showCloudAuthSheet(context) ||
        !context.mounted ||
        !account.isLoggedIn) {
      return false;
    }
  }
  final scope = svc.scope;
  if (!await svc.hasConsent()) {
    if (!context.mounted || svc.scope != scope) return false;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(S.t('使用 MeshDesk 云语音', 'Use MeshDesk cloud voice')),
        content: Text(
          S.t(
            '录音将通过 HTTPS 发送至 MeshDesk 账号服务，并由硅基流动转写。按成功转写的时长计入账号额度，每次向上取整到秒。录音不存入 MeshDesk 数据库，结果在内存保留最多 2 分钟用于重试。',
            'Audio is sent over HTTPS to MeshDesk and processed by SiliconFlow. Successful clips count against your allowance, rounded up to whole seconds. MeshDesk does not store audio in its database. Results are cached in memory for up to two minutes for retries.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(S.t('取消', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(S.t('同意并继续', 'Agree and continue')),
          ),
        ],
      ),
    );
    if (accepted != true || !context.mounted || svc.scope != scope) {
      return false;
    }
    await svc.consent();
  }
  if (!context.mounted || svc.scope != scope || svc.needsConsent) return false;
  await svc.refreshQuota(prepare: true);
  if (!context.mounted || svc.scope != scope) return false;
  final q = svc.quota;
  if (q == null || !q.enabled || q.remaining == 0) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          q == null
              ? S.t(
                  '暂时无法确认语音额度，请重试',
                  'Could not check your voice allowance. Try again.',
                )
              : !q.enabled
              ? S.t(
                  '云语音暂未开启，可在语音设置中选择自定义服务',
                  'Cloud voice unavailable. Choose a custom service in settings.',
                )
              : S.t('今日语音额度已用完', 'Daily voice allowance reached'),
        ),
      ),
    );
    return false;
  }
  return true;
}

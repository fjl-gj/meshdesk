import 'dart:async';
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
    required this.onTranscribed,
    this.onTranscribedForEdit,
    required this.onError,
    this.height = 44,
    this.autoListen = false,
  });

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
  static bool _permGrantedCache = false;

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
    VoiceService.instance.loopListenTick.addListener(_onLoopListenTick);
  }

  void _onLoopListenTick() {
    if (!mounted ||
        !widget.autoListen ||
        widget.disabled ||
        _recording ||
        _starting ||
        _transcribing) {
      return;
    }
    _autoListenTimer?.cancel();
    _autoListenTimer = Timer(const Duration(milliseconds: 380), () {
      if (!mounted ||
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
    _autoListenTimer?.cancel();
    _removeOverlay();
    _stopTimers();
    _overlayState.dispose();
    if (_recording || _starting) {
      unawaited(NativeBridge.cancelRecording());
    }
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
    if (widget.disabled || _transcribing || _recording || _starting) return false;
    if (!VoiceService.instance.isConfigured) {
      _removeOverlay();
      final ok = await showQuickVoiceKeySheet(context);
      if (!ok || !mounted) return false;
    }

    final seq = ++_sessionSeq;
    _starting = true;
    _pendingFinishAction = null;
    _handsFree = handsFree;
    _seconds = 0;
    _level = 0.0;
    _waveTick = 0;
    _dragAction = VoiceReleaseAction.send;

    AppPreferences.instance.hapticMedium();
    if (!handsFree && mounted) {
      _showOverlay();
      setState(() {});
    }

    unawaited(VoiceService.instance.stopSpeaking());

    if (!_permGrantedCache) {
      final granted = await NativeBridge.requestAudioPermission();
      if (!mounted || seq != _sessionSeq) {
        _starting = false;
        _removeOverlay();
        return false;
      }
      if (!granted) {
        _starting = false;
        _removeOverlay();
        if (mounted) setState(() {});
        widget.onError(S.t('需要麦克风权限才能语音输入', 'Microphone permission is required'));
        return false;
      }
      _permGrantedCache = true;
    }

    try {
      await NativeBridge.startRecording();
      if (!mounted || seq != _sessionSeq) {
        unawaited(NativeBridge.cancelRecording());
        _starting = false;
        _removeOverlay();
        return false;
      }
      _starting = false;
      _recording = true;
      _startTimers();
      if (mounted) setState(() {});

      // User already released while AudioRecord was warming up.
      final pending = _pendingFinishAction;
      if (pending != null) {
        _pendingFinishAction = null;
        unawaited(_finishRecording(action: pending));
      }
      return true;
    } catch (e) {
      _starting = false;
      _recording = false;
      _removeOverlay();
      if (mounted) setState(() {});
      widget.onError(S.t('启动录音失败：$e', 'Failed to start recording: $e'));
      return false;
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
        unawaited(_finishRecording(action: _dragAction));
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
      // Immediate zero-latency WeChat-style cancel, even while AudioRecord is warming up.
      _sessionSeq++;
      _pendingFinishAction = null;
      _starting = false;
      _stopTimers();
      final wasRec = _recording;
      setState(() {
        _recording = false;
        _handsFree = false;
        _dragAction = VoiceReleaseAction.send;
        _level = 0.0;
      });
      if (wasRec || cancelled) {
        unawaited(NativeBridge.cancelRecording());
      } else {
        unawaited(NativeBridge.cancelRecording());
      }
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
    _stopTimers();
    _removeOverlay();
    final isCancel = action == VoiceReleaseAction.cancel;
    setState(() {
      _recording = false;
      _handsFree = false;
      _dragAction = VoiceReleaseAction.send;
      _level = 0.0;
    });
    if (isCancel) {
      await NativeBridge.cancelRecording();
      return;
    }
    try {
      final rec = await NativeBridge.stopRecording();
      if (rec == null || rec.durationMs < 320) {
        widget.onError(S.t('说话时间太短', 'Recording too short'));
        return;
      }
      if (rec.peakLevel < 0.012) {
        widget.onError(S.t('未检测到人声，请靠近麦克风', 'No voice detected'));
        return;
      }
      if (mounted) setState(() => _transcribing = true);
      final text = await VoiceService.instance.transcribeFile(rec.path);
      if (!mounted) return;
      if (text.isEmpty) {
        widget.onError(S.t('未识别到有效语音', 'No speech detected'));
      } else {
        AppPreferences.instance.hapticLight();
        if (action == VoiceReleaseAction.editText &&
            widget.onTranscribedForEdit != null) {
          widget.onTranscribedForEdit!(text);
        } else {
          widget.onTranscribed(text);
        }
      }
    } catch (e) {
      if (mounted) widget.onError('$e');
    } finally {
      if (mounted) setState(() => _transcribing = false);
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
            height: 6 +
                14 *
                    (_level *
                            (0.55 +
                                0.45 *
                                    math.sin((_waveTick * 0.8) + i * 0.9).abs()))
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
                  style: TextStyle(color: p.danger, fontSize: 11.5, fontWeight: FontWeight.w600),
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
                  style: const TextStyle(color: Colors.white, fontSize: 11.5, fontWeight: FontWeight.w700),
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
            ? S.t('松开 发送', 'Release to send')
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
                    color: pressed ? p.brandStart : p.border.withValues(alpha: 0.78),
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

Future<bool> showQuickVoiceKeySheet(BuildContext context) async {
  final ctrl = TextEditingController(text: VoiceService.instance.apiKey);
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: context.palette.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) {
      final p = ctx.palette;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          12,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: p.border,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
            ),
            Text(
              S.t('启用语音输入 (SenseVoiceSmall)', 'Enable Voice Input'),
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              S.t(
                '填入硅基流动 API Key 即可免费无限速语音转写，密钥仅保存在本机。',
                'Enter your SiliconFlow API Key for free low-latency STT. Stored locally only.',
              ),
              style: TextStyle(color: p.textSecondary, fontSize: 12.5, height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'SiliconFlow API Key',
                hintText: 'sk-...',
              ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(S.t('稍后', 'Later')),
                ),
                const SizedBox(width: 8),
                ShadButton(
                  size: ShadButtonSize.sm,
                  onPressed: () async {
                    final key = ctrl.text.trim();
                    if (key.isEmpty) return;
                    await VoiceService.instance.saveConfig(apiKey: key);
                    if (ctx.mounted) Navigator.pop(ctx, true);
                  },
                  child: Text(S.t('保存并开始', 'Save')),
                ),
              ],
            ),
          ],
        ),
      );
    },
  );
  ctrl.dispose();
  return saved == true;
}

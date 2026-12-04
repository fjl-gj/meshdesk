import 'dart:async';
import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/app_preferences.dart';
import '../services/native_bridge.dart';
import '../services/voice_service.dart';

class VoiceHoldToTalkBar extends StatefulWidget {
  const VoiceHoldToTalkBar({
    super.key,
    required this.disabled,
    required this.onTranscribed,
    required this.onError,
    this.height = 36,
    this.autoListen = false,
  });

  final bool disabled;
  final ValueChanged<String> onTranscribed;
  final ValueChanged<String> onError;
  final double height;
  final bool autoListen;

  @override
  State<VoiceHoldToTalkBar> createState() => _VoiceHoldToTalkBarState();
}

class _VoiceHoldToTalkBarState extends State<VoiceHoldToTalkBar> {
  bool _recording = false;
  bool _handsFree = false;
  bool _cancelHover = false;
  bool _transcribing = false;
  int _seconds = 0;
  double _level = 0.0;
  int _waveTick = 0;
  Timer? _secTimer;
  Timer? _levelTimer;
  Timer? _autoListenTimer;
  double _startGlobalY = 0;

  @override
  void initState() {
    super.initState();
    VoiceService.instance.loopListenTick.addListener(_onLoopListenTick);
  }

  void _onLoopListenTick() {
    if (!mounted || !widget.autoListen || widget.disabled || _recording || _transcribing) {
      return;
    }
    _autoListenTimer?.cancel();
    _autoListenTimer = Timer(const Duration(milliseconds: 380), () {
      if (!mounted || !widget.autoListen || widget.disabled || _recording || _transcribing) {
        return;
      }
      unawaited(_beginRecording(handsFree: true));
    });
  }

  @override
  void dispose() {
    VoiceService.instance.loopListenTick.removeListener(_onLoopListenTick);
    _autoListenTimer?.cancel();
    _stopTimers();
    if (_recording) {
      unawaited(NativeBridge.cancelRecording());
    }
    super.dispose();
  }

  void _stopTimers() {
    _secTimer?.cancel();
    _secTimer = null;
    _levelTimer?.cancel();
    _levelTimer = null;
  }

  Future<bool> _beginRecording({required bool handsFree, double startY = 0}) async {
    if (widget.disabled || _transcribing || _recording) return false;
    if (!VoiceService.instance.isConfigured) {
      final ok = await showQuickVoiceKeySheet(context);
      if (!ok || !mounted) return false;
    }
    await VoiceService.instance.stopSpeaking();
    final granted = await NativeBridge.requestAudioPermission();
    if (!granted) {
      widget.onError(S.t('需要麦克风权限才能语音输入', 'Microphone permission is required'));
      return false;
    }
    try {
      await NativeBridge.startRecording();
      AppPreferences.instance.hapticMedium();
      _startGlobalY = startY;
      _stopTimers();
      _secTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || !_recording) return;
        setState(() => _seconds++);
        if (_seconds >= 118) {
          unawaited(_finishRecording(cancelled: false));
        }
      });
      _levelTimer = Timer.periodic(const Duration(milliseconds: 90), (_) async {
        if (!mounted || !_recording) return;
        final lvl = await NativeBridge.getRecordingLevel();
        if (mounted && _recording) {
          setState(() {
            _level = lvl;
            _waveTick++;
          });
        }
      });
      if (mounted) {
        setState(() {
          _recording = true;
          _handsFree = handsFree;
          _cancelHover = false;
          _seconds = 0;
          _level = 0.0;
        });
      }
      return true;
    } catch (e) {
      widget.onError(S.t('启动录音失败：$e', 'Failed to start recording: $e'));
      return false;
    }
  }

  Future<void> _onLongPressStart(LongPressStartDetails d) async {
    await _beginRecording(handsFree: false, startY: d.globalPosition.dy);
  }

  void _onLongPressMove(LongPressMoveUpdateDetails d) {
    if (!_recording || _handsFree) return;
    final shouldCancel = (_startGlobalY - d.globalPosition.dy) > 56;
    if (shouldCancel != _cancelHover) {
      AppPreferences.instance.hapticSelection();
      setState(() => _cancelHover = shouldCancel);
    }
  }

  Future<void> _onLongPressEnd(LongPressEndDetails _) async {
    if (!_recording || _handsFree) return;
    await _finishRecording(cancelled: _cancelHover);
  }

  Future<void> _finishRecording({required bool cancelled}) async {
    if (!_recording) return;
    _stopTimers();
    setState(() {
      _recording = false;
      _handsFree = false;
      _cancelHover = false;
      _level = 0.0;
    });
    if (cancelled) {
      await NativeBridge.cancelRecording();
      return;
    }
    try {
      final rec = await NativeBridge.stopRecording();
      if (rec == null || rec.durationMs < 350) {
        widget.onError(S.t('说话时间太短，请重试', 'Recording too short, please try again'));
        return;
      }
      if (rec.peakLevel < 0.012) {
        widget.onError(S.t('未检测到人声，请靠近麦克风说话', 'No voice detected — speak closer to mic'));
        return;
      }
      if (mounted) setState(() => _transcribing = true);
      final text = await VoiceService.instance.transcribeFile(rec.path);
      if (!mounted) return;
      if (text.isEmpty) {
        widget.onError(S.t('未识别到有效语音内容', 'No speech detected'));
      } else {
        AppPreferences.instance.hapticLight();
        widget.onTranscribed(text);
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
            duration: const Duration(milliseconds: 85),
            width: 3,
            height: 6 +
                14 *
                    (_level *
                            (0.55 +
                                0.45 *
                                    math.sin((_waveTick * 0.9) + i * 0.95).abs()))
                        .clamp(0.08, 1.0),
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
              onTap: () => _finishRecording(cancelled: true),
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
              onTap: () => _finishRecording(cancelled: false),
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

    final bg = _recording
        ? (_cancelHover
            ? p.danger.withValues(alpha: 0.16)
            : p.brandStart.withValues(alpha: 0.16))
        : p.surfaceElevated;
    final borderColor = _recording
        ? (_cancelHover ? p.danger : p.brandStart)
        : p.border;
    final fg = _recording
        ? (_cancelHover ? p.danger : p.brandStart)
        : p.textPrimary;

    final label = _transcribing
        ? S.t('正在转写语音...', 'Transcribing...')
        : _recording
            ? (_cancelHover
                ? S.t('松开取消', 'Release to cancel')
                : '${_fmtSec(_seconds)} · ${S.t('上滑取消', 'Slide up')}')
            : S.t('轻点自由说 · 按住速说', 'Tap to talk · Hold for quick');

    return GestureDetector(
      onLongPressStart: _onLongPressStart,
      onLongPressMoveUpdate: _onLongPressMove,
      onLongPressEnd: _onLongPressEnd,
      onTap: () {
        if (!widget.disabled && !_transcribing && !_recording) {
          unawaited(_beginRecording(handsFree: true));
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: widget.height,
        alignment: Alignment.center,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: _recording ? bg : p.surface.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(widget.height / 2),
          border: Border.all(
            color: _recording ? borderColor : p.border.withValues(alpha: 0.65),
            width: _recording ? 1.4 : 1,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (_transcribing)
              SizedBox(
                width: 15,
                height: 15,
                child: CircularProgressIndicator(strokeWidth: 2, color: p.brandStart),
              )
            else if (_recording && !_cancelHover)
              _buildWaveBars(fg)
            else
              Icon(
                _cancelHover ? Icons.delete_outline_rounded : LucideIcons.mic,
                size: 16,
                color: fg,
              ),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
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

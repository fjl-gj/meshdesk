import 'dart:async';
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
  });

  final bool disabled;
  final ValueChanged<String> onTranscribed;
  final ValueChanged<String> onError;

  @override
  State<VoiceHoldToTalkBar> createState() => _VoiceHoldToTalkBarState();
}

class _VoiceHoldToTalkBarState extends State<VoiceHoldToTalkBar> {
  bool _recording = false;
  bool _cancelHover = false;
  bool _transcribing = false;
  int _seconds = 0;
  Timer? _timer;
  double _startGlobalY = 0;

  @override
  void dispose() {
    _timer?.cancel();
    if (_recording) {
      unawaited(NativeBridge.cancelRecording());
    }
    super.dispose();
  }

  Future<void> _onStart(LongPressStartDetails d) async {
    if (widget.disabled || _transcribing) return;
    if (!VoiceService.instance.isConfigured) {
      final ok = await showQuickVoiceKeySheet(context);
      if (!ok || !mounted) return;
    }
    await NativeBridge.stopSpeaking();
    final granted = await NativeBridge.requestAudioPermission();
    if (!granted) {
      widget.onError(S.t('需要麦克风权限才能语音输入', 'Microphone permission is required'));
      return;
    }
    try {
      await NativeBridge.startRecording();
      AppPreferences.instance.hapticMedium();
      _startGlobalY = d.globalPosition.dy;
      _timer?.cancel();
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() => _seconds++);
      });
      if (mounted) {
        setState(() {
          _recording = true;
          _cancelHover = false;
          _seconds = 0;
        });
      }
    } catch (e) {
      widget.onError(S.t('启动录音失败：$e', 'Failed to start recording: $e'));
    }
  }

  void _onMove(LongPressMoveUpdateDetails d) {
    if (!_recording) return;
    final shouldCancel = (_startGlobalY - d.globalPosition.dy) > 56;
    if (shouldCancel != _cancelHover) {
      AppPreferences.instance.hapticSelection();
      setState(() => _cancelHover = shouldCancel);
    }
  }

  Future<void> _onEnd(LongPressEndDetails _) async {
    if (!_recording) return;
    _timer?.cancel();
    final cancelled = _cancelHover;
    setState(() {
      _recording = false;
      _cancelHover = false;
    });
    if (cancelled) {
      await NativeBridge.cancelRecording();
      return;
    }
    await _finishAndTranscribe();
  }

  Future<void> _finishAndTranscribe() async {
    try {
      final rec = await NativeBridge.stopRecording();
      if (rec == null || rec.durationMs < 350) {
        widget.onError(S.t('说话时间太短，请按住重试', 'Recording too short, hold to speak'));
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

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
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
                ? S.t('松开手指 取消发送', 'Release to cancel')
                : S.t('录音中 ${_fmtSec(_seconds)} · 上滑取消', 'Recording ${_fmtSec(_seconds)} · Slide up to cancel'))
            : S.t('按住 说话', 'Hold to Talk');

    return GestureDetector(
      onLongPressStart: _onStart,
      onLongPressMoveUpdate: _onMove,
      onLongPressEnd: _onEnd,
      onTap: () {
        if (!widget.disabled && !_transcribing && !_recording) {
          widget.onError(S.t('请长按按钮说话，松手自动转文字', 'Hold the button to speak'));
        }
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor, width: _recording ? 1.5 : 1),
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
            else
              Icon(
                _cancelHover ? Icons.delete_outline_rounded : LucideIcons.mic,
                size: 17,
                color: fg,
              ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                color: fg,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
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
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (ctx) {
      final p = ctx.palette;
      return Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          18,
          20,
          MediaQuery.of(ctx).viewInsets.bottom + 20,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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

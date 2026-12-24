import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';

enum VoiceReleaseAction { send, cancel, editText }

class VoiceOverlayState {
  const VoiceOverlayState({
    this.autoSend = false,
    this.seconds = 0,
    this.level = 0.0,
    this.waveTick = 0,
    this.action = VoiceReleaseAction.send,
  });

  final bool autoSend;
  final int seconds;
  final double level;
  final int waveTick;
  final VoiceReleaseAction action;
}

/// WeChat-style drag zone resolver with hysteresis to prevent jitter at boundaries.
/// Slide up/up-left (including natural slight right thumb arc) -> cancel;
/// deliberately slide far up-right (dx >= 68) -> transcribe-to-text;
/// stay low -> send.
VoiceReleaseAction resolveVoiceDragAction(
  Offset deltaFromStart, {
  VoiceReleaseAction previous = VoiceReleaseAction.send,
}) {
  final upward = -deltaFromStart.dy;
  final enterUpThreshold = previous == VoiceReleaseAction.send ? 44.0 : 32.0;
  if (upward < enterUpThreshold) return VoiceReleaseAction.send;
  final editThreshold = previous == VoiceReleaseAction.editText ? 52.0 : 68.0;
  if (deltaFromStart.dx >= editThreshold) return VoiceReleaseAction.editText;
  return VoiceReleaseAction.cancel;
}

class VoiceRecordingOverlay extends StatelessWidget {
  const VoiceRecordingOverlay({super.key, required this.stateListenable});

  final ValueListenable<VoiceOverlayState> stateListenable;

  String _fmtSec(int s) {
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final r = (s % 60).toString().padLeft(2, '0');
    return '$m:$r';
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return IgnorePointer(
      ignoring: true,
      child: Material(
        color: Colors.transparent,
        child: ValueListenableBuilder<VoiceOverlayState>(
          valueListenable: stateListenable,
          builder: (context, st, _) {
            final isCancel = st.action == VoiceReleaseAction.cancel;
            final isEdit = st.action == VoiceReleaseAction.editText;
            final bubbleColor = isCancel
                ? const Color(0xFFEF4444)
                : (isEdit ? p.brandStart : const Color(0xFF22C55E));
            final remain = 120 - st.seconds;
            final hint = isCancel
                ? S.t('松开手指，取消发送', 'Release to cancel')
                : isEdit
                ? S.t('松开转文字，可编辑后再发', 'Release to edit text')
                : (remain <= 10
                      ? S.t('还可继续说 $remain 秒', '$remain s remaining')
                      : st.autoSend
                      ? S.t('松开 发送', 'Release to send')
                      : S.t('松开 转文字', 'Release to transcribe'));

            return TweenAnimationBuilder<double>(
              tween: Tween(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 130),
              curve: Curves.easeOutCubic,
              builder: (_, opacity, child) =>
                  Opacity(opacity: opacity, child: child),
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.42),
                      Colors.black.withValues(alpha: 0.76),
                      Colors.black.withValues(alpha: 0.90),
                    ],
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Column(
                    children: [
                      const Spacer(flex: 5),
                      _buildWaveBubble(st, bubbleColor, isCancel: isCancel),
                      const Spacer(flex: 4),
                      _buildTargetRow(
                        isCancel: isCancel,
                        isEdit: isEdit,
                        brand: p.brandStart,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        hint,
                        style: TextStyle(
                          color: isCancel
                              ? const Color(0xFFFCA5A5)
                              : Colors.white.withValues(alpha: 0.94),
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 14),
                      _buildBottomArc(
                        active: st.action == VoiceReleaseAction.send,
                        bottomInset: MediaQuery.paddingOf(context).bottom,
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildWaveBubble(
    VoiceOverlayState st,
    Color bubbleColor, {
    required bool isCancel,
  }) {
    const barCount = 15;
    final center = (barCount - 1) / 2.0;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      curve: Curves.easeOutCubic,
      width: isCancel ? 188 : 220,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      decoration: BoxDecoration(
        color: bubbleColor,
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: bubbleColor.withValues(alpha: 0.36),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 36,
            child: isCancel
                ? const Center(
                    child: Icon(
                      LucideIcons.undo2,
                      size: 30,
                      color: Colors.white,
                    ),
                  )
                : Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < barCount; i++) ...[
                        if (i > 0) const SizedBox(width: 4),
                        Builder(
                          builder: (_) {
                            final dist = (i - center).abs() / center;
                            final env = 1.0 - dist * 0.58;
                            final phase = math
                                .sin((st.waveTick * 0.75) + i * 0.65)
                                .abs();
                            final amp =
                                (0.18 + st.level * (0.45 + 0.55 * phase)) * env;
                            final h = (6 + 26 * amp.clamp(0.12, 1.0));
                            return AnimatedContainer(
                              duration: const Duration(milliseconds: 55),
                              width: 3.5,
                              height: h,
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.94),
                                borderRadius: BorderRadius.circular(999),
                              ),
                            );
                          },
                        ),
                      ],
                    ],
                  ),
          ),
          const SizedBox(height: 10),
          Text(
            _fmtSec(st.seconds),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13.5,
              fontFamily: AppTheme.monoFamily,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.6,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTargetRow({
    required bool isCancel,
    required bool isEdit,
    required Color brand,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 48),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _targetCircle(
            active: isCancel,
            activeBg: const Color(0xFFEF4444),
            activeFg: Colors.white,
            label: S.t('取消', 'Cancel'),
            child: Icon(
              LucideIcons.x,
              size: isCancel ? 28 : 22,
              color: isCancel
                  ? Colors.white
                  : Colors.white.withValues(alpha: 0.78),
            ),
          ),
          _targetCircle(
            active: isEdit,
            activeBg: Colors.white,
            activeFg: brand,
            label: S.t('转文字', 'To text'),
            child: Text(
              S.t('文', 'Aa'),
              style: TextStyle(
                color: isEdit ? brand : Colors.white.withValues(alpha: 0.82),
                fontSize: isEdit ? 22 : 18,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _targetCircle({
    required bool active,
    required Color activeBg,
    required Color activeFg,
    required String label,
    required Widget child,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutBack,
          width: active ? 74 : 62,
          height: active ? 74 : 62,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active ? activeBg : Colors.white.withValues(alpha: 0.14),
            shape: BoxShape.circle,
            border: Border.all(
              color: active
                  ? activeFg.withValues(alpha: 0.35)
                  : Colors.white.withValues(alpha: 0.18),
              width: active ? 2 : 1,
            ),
          ),
          child: child,
        ),
        const SizedBox(height: 8),
        Text(
          label,
          style: TextStyle(
            color: active ? Colors.white : Colors.white.withValues(alpha: 0.62),
            fontSize: 12,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ],
    );
  }

  Widget _buildBottomArc({required bool active, required double bottomInset}) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 140),
      width: double.infinity,
      height: 112 + bottomInset,
      padding: EdgeInsets.only(bottom: bottomInset + 14),
      decoration: BoxDecoration(
        color: active
            ? const Color(0xFFD4D4D8)
            : Colors.white.withValues(alpha: 0.14),
        borderRadius: const BorderRadius.vertical(
          top: Radius.elliptical(440, 110),
        ),
      ),
      alignment: Alignment.center,
      child: Icon(
        LucideIcons.audioLines,
        size: 30,
        color: active
            ? const Color(0xFF18181B)
            : Colors.white.withValues(alpha: 0.55),
      ),
    );
  }
}

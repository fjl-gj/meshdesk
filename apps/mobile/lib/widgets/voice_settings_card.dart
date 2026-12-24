import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/native_bridge.dart';
import '../services/voice_service.dart';
import '../services/cloud_account_service.dart';
import 'cloud_auth_sheet.dart';

class VoiceSettingsCard extends StatefulWidget {
  const VoiceSettingsCard({super.key});

  @override
  State<VoiceSettingsCard> createState() => _VoiceSettingsCardState();
}

class _VoiceSettingsCardState extends State<VoiceSettingsCard> {
  final _keyCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _modelCtrl = TextEditingController();
  bool _obscureKey = true;
  bool _showAdvanced = false;
  bool _savedHint = false;
  bool _testingTts = false;
  String? _ttsFeedback;
  bool _ttsIsError = false;

  VoiceService get _svc => VoiceService.instance;

  @override
  void initState() {
    super.initState();
    _syncFromService();
    _showAdvanced = _svc.custom;
    _svc.refreshQuota();
  }

  void _syncFromService() {
    if (_keyCtrl.text != _svc.apiKey) _keyCtrl.text = _svc.apiKey;
    if (_urlCtrl.text != _svc.apiUrl) _urlCtrl.text = _svc.apiUrl;
    if (_modelCtrl.text != _svc.model) _modelCtrl.text = _svc.model;
  }

  @override
  void dispose() {
    _keyCtrl.dispose();
    _urlCtrl.dispose();
    _modelCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveCredentials() async {
    try {
      if (_urlCtrl.text.trim() != _svc.apiUrl &&
          _keyCtrl.text.trim() == _svc.apiKey &&
          _svc.apiKey.isNotEmpty) {
        throw VoiceError(
          S.t('更换服务地址时请填写对应的新密钥', 'Enter a new key when changing the endpoint'),
        );
      }
      await _svc.saveConfig(
        apiKey: _keyCtrl.text,
        apiUrl: _urlCtrl.text,
        model: _modelCtrl.text,
      );
      if (!_svc.custom) await _svc.refreshQuota();
    } on VoiceError catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }
    if (!mounted) return;
    setState(() => _savedHint = true);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _savedHint = false);
    });
  }

  Future<void> _testTts() async {
    if (_testingTts) return;
    setState(() {
      _testingTts = true;
      _ttsFeedback = null;
      _ttsIsError = false;
    });
    final sample = S.t(
      '语音播报已就绪，AI 完成任务后会自动为你播报摘要。',
      'Voice playback is ready. Completed replies will be read aloud.',
    );
    final res = await NativeBridge.speakText(
      sample,
      lang: S.isEn ? 'en' : 'zh',
      rate: _svc.speechRate,
    );
    if (!mounted) return;
    setState(() {
      _testingTts = false;
      if (res.ok) {
        _ttsIsError = res.muted;
        if (res.warning.isNotEmpty) {
          _ttsFeedback = res.warning;
        } else {
          final eng = res.engine.isNotEmpty ? ' (${res.engine})' : '';
          _ttsFeedback = S.t('已开始试听播报$eng', 'Playing sample audio$eng');
        }
      } else {
        _ttsIsError = true;
        _ttsFeedback = res.error.isNotEmpty
            ? res.error
            : S.t(
                '系统语音引擎不可用，请检查手机「文字转语音」设置',
                'System TTS engine unavailable. Check Android Text-to-Speech settings.',
              );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _svc,
        AppStrings.instance,
        CloudAccountService.instance,
      ]),
      builder: (context, _) => ShadCard(
        padding: const EdgeInsets.all(16),
        radius: BorderRadius.circular(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(LucideIcons.mic, size: 17, color: p.textPrimary),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    S.t('语音助手 (STT / TTS)', 'Voice Assistant (STT / TTS)'),
                    style: TextStyle(
                      color: p.textPrimary,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: (_svc.isConfigured ? p.onlineGreen : p.textSecondary)
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _svc.custom ? S.t('自定义', 'Custom') : S.t('云语音', 'Cloud'),
                    style: TextStyle(
                      color: _svc.isConfigured
                          ? p.onlineGreen
                          : p.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (!_svc.custom) ...[
              Text(
                S.t(
                  '使用 MeshDesk 账号额度，由硅基流动转写。无需下载语音包。',
                  'Uses your MeshDesk allowance and SiliconFlow transcription. No model download.',
                ),
                style: TextStyle(
                  color: p.textSecondary,
                  fontSize: 12,
                  height: 1.4,
                ),
              ),
              if (!_svc.loggedIn)
                TextButton(
                  onPressed: () async {
                    if (await showCloudAuthSheet(context)) {
                      await _svc.refreshQuota();
                    }
                  },
                  child: Text(S.t('登录 MeshDesk', 'Sign in to MeshDesk')),
                )
              else
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _svc.quota == null
                            ? S.t('暂未获取额度', 'Quota unavailable')
                            : !_svc.quota!.enabled
                            ? S.t('云语音暂未开启', 'Cloud voice is off')
                            : S.t(
                                '今日剩余 ${_svc.quota!.remaining} / ${_svc.quota!.limit} 秒 · 北京时间零点重置',
                                'Today ${_svc.quota!.remaining} / ${_svc.quota!.limit} s left · Resets at 00:00 UTC+8',
                              ),
                        style: TextStyle(color: p.textSecondary, fontSize: 12),
                      ),
                    ),
                    IconButton(
                      tooltip: S.t('刷新额度', 'Refresh usage'),
                      onPressed: _svc.refreshQuota,
                      icon: const Icon(LucideIcons.refreshCw, size: 16),
                    ),
                  ],
                ),
            ] else
              TextButton(
                onPressed: () async {
                  await _svc.saveConfig(custom: false);
                  if (mounted) setState(() => _showAdvanced = false);
                  await _svc.refreshQuota();
                },
                child: Text(
                  S.t('切换到 MeshDesk 云语音', 'Switch to MeshDesk cloud voice'),
                ),
              ),
            const SizedBox(height: 10),
            Row(
              children: [
                ShadButton.outline(
                  size: ShadButtonSize.sm,
                  onPressed: _testingTts ? null : _testTts,
                  child: Text(
                    _testingTts
                        ? S.t('试听中...', 'Testing...')
                        : S.t('试听播报', 'Test TTS'),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
                const Spacer(),
                TextButton(
                  onPressed: () =>
                      setState(() => _showAdvanced = !_showAdvanced),
                  child: Text(
                    _showAdvanced
                        ? S.t('收起高级', 'Hide')
                        : S.t('自定义接口', 'Advanced'),
                    style: TextStyle(color: p.textSecondary, fontSize: 12),
                  ),
                ),
              ],
            ),
            if (_ttsFeedback != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: (_ttsIsError ? p.danger : p.onlineGreen).withValues(
                    alpha: 0.10,
                  ),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: (_ttsIsError ? p.danger : p.onlineGreen).withValues(
                      alpha: 0.35,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _ttsIsError
                          ? LucideIcons.circleAlert
                          : LucideIcons.volume2,
                      size: 15,
                      color: _ttsIsError ? p.danger : p.onlineGreen,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _ttsFeedback!,
                        style: TextStyle(
                          color: _ttsIsError ? p.danger : p.onlineGreen,
                          fontSize: 11.5,
                          height: 1.35,
                        ),
                      ),
                    ),
                    if (_ttsIsError)
                      TextButton(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => NativeBridge.openTtsSettings(),
                        child: Text(
                          S.t('系统语音设置', 'TTS Settings'),
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            if (_showAdvanced) ...[
              const SizedBox(height: 8),
              Text(
                S.t(
                  '可选。保存后录音直传自定义服务，不占账号额度。清空并保存可删除密钥。',
                  'Optional. Sends audio directly to your provider. Clear and save to delete the key.',
                ),
                style: TextStyle(color: p.textSecondary, fontSize: 12),
              ),
              if (_svc.secureStoreFailed)
                Text(S.t('请重新配置安全存储中的密钥', 'Please reconfigure your saved key')),
              TextField(
                controller: _keyCtrl,
                obscureText: _obscureKey,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: 'STT API Key',
                  hintText: 'sk-...',
                  isDense: true,
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscureKey
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                  ),
                ),
              ),
              const SizedBox(height: 10),

              const SizedBox(height: 8),
              TextField(
                controller: _urlCtrl,
                decoration: InputDecoration(
                  labelText: S.t('转写接口地址 (OpenAI 兼容)', 'STT Endpoint URL'),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _modelCtrl,
                decoration: InputDecoration(
                  labelText: S.t('模型名称', 'Model ID'),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 8),
              ShadButton(
                size: ShadButtonSize.sm,
                onPressed: _saveCredentials,
                child: Text(
                  _savedHint
                      ? S.t('已保存', 'Saved')
                      : S.t('保存自定义配置', 'Save custom settings'),
                ),
              ),
            ],
            const Divider(height: 22),
            _toggleRow(
              p,
              title: S.t('松手自动发送', 'Auto-send on release'),
              subtitle: S.t(
                '开启后识别完成直接发送；关闭则先填入输入框校对',
                'Send immediately after STT; otherwise fill input first',
              ),
              value: _svc.autoSend,
              onChanged: (v) => _svc.saveConfig(autoSend: v),
            ),
            const SizedBox(height: 8),
            _toggleRow(
              p,
              title: S.t('回复完成语音播报', 'Speak completed replies'),
              subtitle: S.t(
                '自动剥离代码块与符号，只朗读核心结论',
                'Strips code blocks and reads the concise summary aloud',
              ),
              value: _svc.ttsEnabled,
              onChanged: (v) => _svc.saveConfig(ttsEnabled: v),
            ),
            const SizedBox(height: 8),
            _toggleRow(
              p,
              title: S.t('仅佩戴耳机/蓝牙时播报', 'Headset / Bluetooth only'),
              subtitle: S.t(
                '防止在公共场合手机外放',
                'Prevents speaker playback in public places',
              ),
              value: _svc.ttsHeadsetOnly,
              onChanged: (v) => _svc.saveConfig(ttsHeadsetOnly: v),
            ),
            const SizedBox(height: 8),
            _toggleRow(
              p,
              title: S.t('连续免提对话（连说模式）', 'Continuous Hands-Free Loop'),
              subtitle: S.t(
                '需开启自动发送和回复播报，仅在当前会话前台继续聆听',
                'Requires auto-send and spoken replies. Listens only in the current foreground chat.',
              ),
              value: _svc.loopEnabled,
              onChanged: _svc.autoSend && _svc.ttsEnabled
                  ? (v) => _svc.saveConfig(continuousLoop: v)
                  : null,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        S.t('播报语速', 'Speech Speed'),
                        style: TextStyle(
                          color: p.textPrimary,
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        S.t(
                          '推荐 1.25x，快速听完长回复摘要',
                          '1.25x is crisp for long AI summaries',
                        ),
                        style: TextStyle(
                          color: p.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: p.bg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: p.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final r in const [0.9, 1.0, 1.25, 1.5])
                        GestureDetector(
                          onTap: () => _svc.saveConfig(speechRate: r),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 140),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: (_svc.speechRate - r).abs() < 0.05
                                  ? p.surfaceElevated
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Text(
                              '${r}x',
                              style: TextStyle(
                                color: (_svc.speechRate - r).abs() < 0.05
                                    ? p.textPrimary
                                    : p.textSecondary,
                                fontSize: 11.5,
                                fontWeight: (_svc.speechRate - r).abs() < 0.05
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _toggleRow(
    AppPalette p, {
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: p.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(color: p.textSecondary, fontSize: 11.5),
              ),
            ],
          ),
        ),
        Switch.adaptive(value: value, onChanged: onChanged),
      ],
    );
  }
}

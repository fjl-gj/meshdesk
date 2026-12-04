import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../services/native_bridge.dart';
import '../services/voice_service.dart';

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
    _svc.addListener(_syncFromService);
  }

  void _syncFromService() {
    if (_keyCtrl.text != _svc.apiKey) _keyCtrl.text = _svc.apiKey;
    if (_urlCtrl.text != _svc.apiUrl) _urlCtrl.text = _svc.apiUrl;
    if (_modelCtrl.text != _svc.model) _modelCtrl.text = _svc.model;
  }

  @override
  void dispose() {
    _svc.removeListener(_syncFromService);
    _keyCtrl.dispose();
    _urlCtrl.dispose();
    _modelCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveCredentials() async {
    await _svc.saveConfig(
      apiKey: _keyCtrl.text,
      apiUrl: _urlCtrl.text,
      model: _modelCtrl.text,
    );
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
            : S.t('系统语音引擎不可用，请检查手机「文字转语音」设置',
                'System TTS engine unavailable. Check Android Text-to-Speech settings.');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListenableBuilder(
      listenable: Listenable.merge([_svc, AppStrings.instance]),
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
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: (_svc.isConfigured ? p.onlineGreen : p.textSecondary)
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    _svc.isConfigured
                        ? S.t('已配置', 'Ready')
                        : S.t('未配置 Key', 'No Key'),
                    style: TextStyle(
                      color: _svc.isConfigured ? p.onlineGreen : p.textSecondary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              S.t(
                '默认对接硅基流动 SenseVoiceSmall（免费无限速），密钥仅保存在本机并由手机直连，不经过中继。',
                'Defaults to SiliconFlow SenseVoiceSmall (free). API key stays local on device and connects directly.',
              ),
              style: TextStyle(color: p.textSecondary, fontSize: 12, height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _keyCtrl,
              obscureText: _obscureKey,
              decoration: InputDecoration(
                labelText: 'SiliconFlow / STT API Key',
                hintText: 'sk-...',
                isDense: true,
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscureKey ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                    size: 18,
                  ),
                  onPressed: () => setState(() => _obscureKey = !_obscureKey),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                ShadButton(
                  size: ShadButtonSize.sm,
                  onPressed: _saveCredentials,
                  child: Text(
                    _savedHint ? S.t('已保存', 'Saved') : S.t('保存配置', 'Save'),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                ),
                const SizedBox(width: 8),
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
                  onPressed: () => setState(() => _showAdvanced = !_showAdvanced),
                  child: Text(
                    _showAdvanced ? S.t('收起高级', 'Hide') : S.t('自定义接口', 'Advanced'),
                    style: TextStyle(color: p.textSecondary, fontSize: 12),
                  ),
                ),
              ],
            ),
            if (_ttsFeedback != null) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: (_ttsIsError ? p.danger : p.onlineGreen).withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: (_ttsIsError ? p.danger : p.onlineGreen).withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      _ttsIsError ? LucideIcons.circleAlert : LucideIcons.volume2,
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
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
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
                '语音发完播报结论后自动进入下一轮聆听，适合开车/散步',
                'Auto-sends voice, speaks reply summary, then listens again',
              ),
              value: _svc.continuousLoop,
              onChanged: (v) => _svc.saveConfig(continuousLoop: v),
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
                        style: TextStyle(color: p.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w500),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        S.t('推荐 1.25x，快速听完长回复摘要', '1.25x is crisp for long AI summaries'),
                        style: TextStyle(color: p.textSecondary, fontSize: 11.5),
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
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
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
    required ValueChanged<bool> onChanged,
  }) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(color: p.textPrimary, fontSize: 13.5, fontWeight: FontWeight.w500)),
              const SizedBox(height: 2),
              Text(subtitle, style: TextStyle(color: p.textSecondary, fontSize: 11.5)),
            ],
          ),
        ),
        Switch.adaptive(value: value, onChanged: onChanged),
      ],
    );
  }
}

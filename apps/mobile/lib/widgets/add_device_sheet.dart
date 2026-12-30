import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';
import '../services/direct_bridge_client.dart';
import '../services/link_parser.dart';
import 'gradient_button.dart';

class AddDeviceResult {
  const AddDeviceResult({
    required this.parsed,
    required this.name,
    this.note,
    this.clientDeviceId,
    this.sharedKey,
  });

  final ParsedLink parsed;
  final String name;
  final String? note;
  final String? clientDeviceId;
  final String? sharedKey;
}

class AddDeviceSheet extends StatefulWidget {
  const AddDeviceSheet({super.key, this.initialRaw, this.expectedHostId});
  final String? expectedHostId;
  final String? initialRaw;

  @override
  State<AddDeviceSheet> createState() => _AddDeviceSheetState();
}

class _AddDeviceSheetState extends State<AddDeviceSheet> {
  final _linkCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _noteCtrl = TextEditingController();
  ParsedLink? _parsed;
  String? _error;
  bool _pairing = false;
  bool _showDetails = true;

  @override
  void initState() {
    super.initState();
    if (widget.initialRaw != null) {
      _linkCtrl.text = widget.initialRaw!;
      _onLinkChanged(widget.initialRaw!);
      _showDetails = _parsed == null;
    }
  }

  @override
  void dispose() {
    _linkCtrl.dispose();
    _nameCtrl.dispose();
    _noteCtrl.dispose();
    super.dispose();
  }

  void _onLinkChanged(String value) {
    final parsed = LinkParser.parse(value);
    final autoName =
        _nameCtrl.text.trim().isEmpty ||
        _nameCtrl.text == _parsed?.suggestedName;
    setState(() {
      _parsed = parsed;
      _error = value.trim().isNotEmpty && parsed == null
          ? S.t(
              '无法识别，请输入 meshdesk-pair:// 一次性安全配对链接或受支持的远程链接',
              'Unrecognized link. Enter a meshdesk-pair:// URI or supported remote URL.',
            )
          : null;
      if (parsed != null && autoName) {
        _nameCtrl.text = parsed.suggestedName;
      }
    });
  }

  Future<void> _pasteClipboard() async {
    final previous = _linkCtrl.text;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted || _pairing || _linkCtrl.text != previous) return;
    final text = data?.text?.trim();
    if (text == null || text.isEmpty) return;
    _showDetails = true;
    _linkCtrl.text = text;
    _onLinkChanged(text);
  }

  Future<void> _submit() async {
    final parsed = _parsed;
    if (parsed == null || _pairing) return;
    if (widget.expectedHostId != null &&
        (!parsed.needsE2eePairing ||
            parsed.bridgePub != widget.expectedHostId)) {
      setState(
        () => _error = S.t(
          '二维码与所选电脑不匹配，请重新扫码',
          'The code belongs to another PC. Scan again.',
        ),
      );
      return;
    }
    final name = _nameCtrl.text.trim().isEmpty
        ? parsed.suggestedName
        : _nameCtrl.text.trim();
    final note = _noteCtrl.text.trim().isEmpty ? null : _noteCtrl.text.trim();

    if (!parsed.needsE2eePairing) {
      Navigator.of(context)
          .pop(AddDeviceResult(parsed: parsed, name: name, note: note));
      return;
    }

    setState(() {
      _pairing = true;
      _error = null;
    });
    try {
      final outcome = await DirectBridgeClient.pairDevice(
        endpoint: parsed.endpoint,
        bridgePub: parsed.bridgePub!,
        pairCode: parsed.pairCode!,
      );
      if (!mounted) return;
      Navigator.of(context).pop(
        AddDeviceResult(
          parsed: parsed,
          name: name,
          note: note,
          clientDeviceId: outcome.clientDeviceId,
          sharedKey: outcome.sharedKey,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _pairing = false;
        _error = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final isE2ee = _parsed?.needsE2eePairing == true;
    final accent = _parsed?.mode == ConnectionMode.directBridge
        ? p.directAccent
        : p.brandStart;

    return AnimatedPadding(
      duration: const Duration(milliseconds: 140),
      padding: EdgeInsets.only(bottom: bottom),
      child: Material(
        color: p.surface,
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppLayout.sheetRadius),
        ),
        clipBehavior: Clip.antiAlias,
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              AppLayout.page,
              12,
              AppLayout.page,
              20,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      S.t('添加远程主机', 'Add Remote Host'),
                      style: AppLayout.title,
                    ),
                    if (_showDetails)
                      TextButton.icon(
                        onPressed: _pairing ? null : _pasteClipboard,
                        icon: const Icon(Icons.content_paste_rounded, size: 18),
                        label: Text(S.t('从剪贴板粘贴', 'Paste')),
                      )
                    else
                      TextButton(
                        onPressed: _pairing
                            ? null
                            : () => setState(() => _showDetails = true),
                        child: Text(S.t('编辑详情', 'Edit details')),
                      ),
                  ],
                ),
                if (_showDetails) ...[
                  const SizedBox(height: 12),
                  TextField(
                    enabled: !_pairing,
                    controller: _linkCtrl,
                    onChanged: _onLinkChanged,
                    autocorrect: false,
                    enableSuggestions: false,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: S.t('配对或远控链接', 'Pairing or remote link'),
                      hintText: 'meshdesk-pair://…',
                    ),
                  ),
                ],
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: AppLayout.detail.copyWith(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ),
                if (_parsed != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: accent.withValues(alpha: 0.3)),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          isE2ee ? Icons.lock_rounded : Icons.verified_rounded,
                          size: 16,
                          color: accent,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isE2ee
                                ? S.t(
                                    '一次性加密配对 · ${Uri.tryParse(_parsed!.endpoint)?.host ?? ''}',
                                    'One-time encrypted pairing · ${Uri.tryParse(_parsed!.endpoint)?.host ?? ''}',
                                  )
                                : S.t(
                                    '已识别为「${_parsed!.officialProvider?.label ?? _parsed!.mode.label}」',
                                    'Detected ${_parsed!.officialProvider?.label ?? _parsed!.mode.label}',
                                  ),
                            style: TextStyle(
                              color: accent,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  enabled: !_pairing,
                  controller: _nameCtrl,
                  decoration: InputDecoration(
                    labelText: S.t('主机名称', 'Host Name'),
                  ),
                ),
                if (_showDetails) ...[
                  const SizedBox(height: 12),
                  TextField(
                    enabled: !_pairing,
                    controller: _noteCtrl,
                    decoration: InputDecoration(
                      labelText: S.t('备注（可选）', 'Note (Optional)'),
                    ),
                  ),
                ],
                if (isE2ee) ...[
                  const SizedBox(height: 14),
                  Text(
                    S.t(
                      '请核对地址和主机名称。保存后，这台手机可以访问电脑授权的项目。配对码过期请在电脑重新生成。',
                      'Check the address and host name. Saving gives this phone access to authorized projects. Generate a new code on the computer if it expires.',
                    ),
                    style: TextStyle(color: p.textSecondary, fontSize: 12.5, height: 1.5),
                  ),
                ],
                const SizedBox(height: 18),
                GradientActionButton(
                  label: _pairing
                      ? S.t(
                          '正在执行 E2EE 密钥协商...',
                          'Completing E2EE key exchange...',
                        )
                      : isE2ee
                      ? S.t('安全配对并保存', 'Pair & Save')
                      : S.t('保存并接入主机', 'Save & Connect'),
                  icon: isE2ee ? Icons.lock_open_rounded : Icons.check_rounded,
                  height: 50,
                  onTap: (_parsed == null || _pairing) ? null : _submit,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

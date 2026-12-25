import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';
import '../models/ssh_host.dart';
import '../services/app_preferences.dart';
import '../services/direct_bridge_client.dart';
import '../widgets/approval_banner.dart';

enum _TermLineKind { prompt, stdout, stderr, status }

class _TermLine {
  const _TermLine(this.kind, this.text);
  final _TermLineKind kind;
  final String text;
}

class TerminalSessionScreen extends StatefulWidget {
  const TerminalSessionScreen._({
    required this.title,
    this.bridgeClient,
    this.initialCwd = '',
    this.sshHost,
  });

  factory TerminalSessionScreen.bridge({
    required DirectBridgeClient client,
    required String title,
    String initialCwd = '',
  }) => TerminalSessionScreen._(title: title, bridgeClient: client, initialCwd: initialCwd);

  factory TerminalSessionScreen.ssh({required SshHostProfile host}) =>
      TerminalSessionScreen._(title: host.name, sshHost: host);

  final String title;
  final DirectBridgeClient? bridgeClient;
  final String initialCwd;
  final SshHostProfile? sshHost;

  @override
  State<TerminalSessionScreen> createState() => _TerminalSessionScreenState();
}

class _TerminalSessionScreenState extends State<TerminalSessionScreen> {
  static final _ansiRe = RegExp(r'\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*\x07|[@-Z\\-_])');

  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  final List<_TermLine> _lines = [];
  final List<String> _history = [];
  int _histIdx = -1;

  // Bridge E2EE mode state
  late String _cwd = widget.initialCwd;
  String? _activeRunId;
  StreamSubscription<TerminalStreamEvent>? _bridgeSub;

  // Standard SSH mode state
  SSHClient? _sshClient;
  SSHSession? _sshShell;
  StreamSubscription<Uint8List>? _sshOutSub;
  StreamSubscription<Uint8List>? _sshErrSub;
  bool _sshConnecting = false;
  bool _sshConnected = false;

  bool get _isBridge => widget.bridgeClient != null;
  bool get _busy => _isBridge ? _activeRunId != null : _sshConnecting;

  @override
  void initState() {
    super.initState();
    if (_isBridge) {
      _append(
        _TermLineKind.status,
        S.t(
          '已接入 Bridge 免配置 E2EE 穿透终端${_cwd.isNotEmpty ? ' · $_cwd' : ''}',
          'Connected to Bridge E2EE Shell${_cwd.isNotEmpty ? ' · $_cwd' : ''}',
        ),
      );
    } else {
      _connectSsh();
    }
  }

  @override
  void dispose() {
    _bridgeSub?.cancel();
    if (_activeRunId != null && widget.bridgeClient != null) {
      unawaited(widget.bridgeClient!.cancelTerminalRun(_activeRunId!));
    }
    _closeSsh();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  String _stripAnsi(String raw) => raw.replaceAll(_ansiRe, '').replaceAll('\r', '');

  void _append(_TermLineKind kind, String text) {
    final cleaned = _stripAnsi(text);
    if (cleaned.isEmpty) return;
    if (!mounted) return;
    setState(() {
      if (_lines.isNotEmpty &&
          _lines.last.kind == kind &&
          (kind == _TermLineKind.stdout || kind == _TermLineKind.stderr) &&
          _lines.last.text.length < 4000) {
        _lines[_lines.length - 1] = _TermLine(kind, _lines.last.text + cleaned);
      } else {
        _lines.add(_TermLine(kind, cleaned));
      }
      if (_lines.length > 400) {
        _lines.removeRange(0, _lines.length - 400);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollCtrl.hasClients) {
        _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
      }
    });
  }

  Future<void> _connectSsh() async {
    final host = widget.sshHost;
    if (host == null || _sshConnecting) return;
    _closeSsh();
    setState(() {
      _sshConnecting = true;
      _sshConnected = false;
    });
    _append(_TermLineKind.status, 'Connecting SSH ${host.addressLabel}...');
    try {
      final socket = await SSHSocket.connect(host.host, host.port, timeout: const Duration(seconds: 12));
      List<SSHKeyPair>? keys;
      if (host.authType == SshAuthType.privateKey && host.secret.trim().isNotEmpty) {
        keys = SSHKeyPair.fromPem(host.secret.trim(), host.passphrase.isEmpty ? null : host.passphrase);
      }
      final client = SSHClient(
        socket,
        username: host.username,
        identities: keys,
        onPasswordRequest: host.authType == SshAuthType.password ? () => host.secret : null,
      );
      await client.authenticated;
      final shell = await client.shell(pty: const SSHPtyConfig(width: 100, height: 32));
      if (!mounted) {
        shell.close();
        client.close();
        return;
      }
      _sshClient = client;
      _sshShell = shell;
      setState(() {
        _sshConnecting = false;
        _sshConnected = true;
      });
      _append(_TermLineKind.status, 'SSH connected (${host.addressLabel})');
      _sshOutSub = shell.stdout.listen(
        (data) => _append(_TermLineKind.stdout, utf8.decode(data, allowMalformed: true)),
        onDone: () {
          if (mounted) {
            setState(() => _sshConnected = false);
            _append(_TermLineKind.status, S.t('SSH 会话已关闭', 'SSH session closed'));
          }
        },
      );
      _sshErrSub = shell.stderr.listen(
        (data) => _append(_TermLineKind.stderr, utf8.decode(data, allowMalformed: true)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sshConnecting = false;
        _sshConnected = false;
      });
      _append(_TermLineKind.stderr, 'SSH error: $e\n');
    }
  }

  void _closeSsh() {
    _sshOutSub?.cancel();
    _sshErrSub?.cancel();
    _sshOutSub = null;
    _sshErrSub = null;
    try {
      _sshShell?.close();
      _sshClient?.close();
    } catch (_) {}
    _sshShell = null;
    _sshClient = null;
  }

  void _runCommand([String? override]) {
    final cmd = (override ?? _inputCtrl.text).trim();
    if (cmd.isEmpty) return;
    if (override == null) _inputCtrl.clear();
    if (_history.isEmpty || _history.last != cmd) {
      _history.add(cmd);
    }
    _histIdx = _history.length;
    AppPreferences.instance.hapticLight();

    if (!_isBridge) {
      if (_sshShell == null || !_sshConnected) {
        _append(_TermLineKind.stderr, S.t('SSH 未连接，请点右上角重连\n', 'SSH disconnected\n'));
        return;
      }
      _sshShell!.write(Uint8List.fromList(utf8.encode('$cmd\n')));
      return;
    }

    if (_activeRunId != null) {
      _append(
        _TermLineKind.status,
        S.t('当前命令运行中，可点 Ctrl+C 中断', 'Command running — tap Ctrl+C to interrupt'),
      );
      return;
    }
    final prefix = _cwd.isNotEmpty ? '${_cwd.split(RegExp(r'[/\\]')).last} \$ ' : '\$ ';
    _append(_TermLineKind.prompt, '$prefix$cmd');
    final runId = 'term_${DateTime.now().microsecondsSinceEpoch}';
    setState(() => _activeRunId = runId);
    _bridgeSub?.cancel();
    _bridgeSub = widget.bridgeClient!
        .execTerminalStream(runId: runId, command: cmd, cwd: _cwd)
        .listen(
          (evt) {
            if (!mounted) return;
            switch (evt.type) {
              case 'cwd':
                if (evt.cwd.isNotEmpty) setState(() => _cwd = evt.cwd);
              case 'stdout':
                _append(_TermLineKind.stdout, evt.text);
              case 'stderr':
                _append(_TermLineKind.stderr, evt.text);
              case 'status':
                _append(_TermLineKind.status, evt.text);
              case 'error':
                _append(_TermLineKind.stderr, '${evt.text}\n');
              case 'exit':
                if (evt.cwd.isNotEmpty) setState(() => _cwd = evt.cwd);
                if (evt.code != 0) {
                  _append(_TermLineKind.status, '[exit ${evt.code}]');
                }
            }
          },
          onDone: () {
            if (mounted && _activeRunId == runId) {
              setState(() => _activeRunId = null);
            }
          },
          onError: (e) {
            if (mounted) {
              _append(_TermLineKind.stderr, '$e\n');
              if (_activeRunId == runId) setState(() => _activeRunId = null);
            }
          },
        );
  }

  Future<void> _interrupt() async {
    AppPreferences.instance.hapticMedium();
    if (_isBridge) {
      final rid = _activeRunId;
      if (rid != null) {
        final ok = await widget.bridgeClient!.cancelTerminalRun(rid);
        if (!mounted || _activeRunId != rid) return;
        _append(
          _TermLineKind.status,
          ok ? '^C' : S.t('未确认命令已停止，请检查主机', 'Stop unconfirmed. Check the host.'),
        );
      }
      return;
    }
    if (_sshShell != null && _sshConnected) {
      _sshShell!.write(Uint8List.fromList(const [3])); // Ctrl+C
      _append(_TermLineKind.status, '^C');
    }
  }

  void _historyNav(int delta) {
    if (_history.isEmpty) return;
    final next = (_histIdx + delta).clamp(0, _history.length);
    _histIdx = next;
    final txt = next < _history.length ? _history[next] : '';
    _inputCtrl.value = TextEditingValue(
      text: txt,
      selection: TextSelection.collapsed(offset: txt.length),
    );
  }

  Color _lineColor(_TermLineKind k) {
    switch (k) {
      case _TermLineKind.prompt:
        return const Color(0xFF38BDF8);
      case _TermLineKind.stdout:
        return const Color(0xFFE4E4E7);
      case _TermLineKind.stderr:
        return const Color(0xFFFCA5A5);
      case _TermLineKind.status:
        return const Color(0xFF86EFAC);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final subtitle = _isBridge
        ? (_cwd.isNotEmpty ? _cwd : S.t('Bridge 免配置 E2EE 终端', 'Bridge E2EE Shell'))
        : (widget.sshHost?.addressLabel ?? 'SSH');

    return Scaffold(
      backgroundColor: const Color(0xFF0B0D11),
      appBar: AppBar(
        backgroundColor: const Color(0xFF12141A),
        foregroundColor: Colors.white,
        titleSpacing: 0,
        toolbarHeight: 16 + MediaQuery.textScalerOf(context).scale(40),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w600),
            ),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 13, fontFamily: 'JetBrainsMono'),
            ),
          ],
        ),
        actions: [
          if (!_isBridge)
            IconButton(
              tooltip: S.t('重新连接', 'Reconnect'),
              onPressed: _sshConnecting ? null : _connectSsh,
              icon: Icon(
                LucideIcons.refreshCw,
                size: 18,
                color: _sshConnected ? const Color(0xFF22C55E) : const Color(0xFFF59E0B),
              ),
            ),
          IconButton(
            tooltip: S.t('清屏', 'Clear'),
            onPressed: () => setState(() => _lines.clear()),
            icon: const Icon(LucideIcons.eraser, size: 18),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_isBridge) ApprovalBanner(deviceId: widget.bridgeClient!.device.id),
          Expanded(
            child: SelectionArea(
              child: ListView.builder(
                controller: _scrollCtrl,
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
                itemCount: _lines.length,
                itemBuilder: (_, i) {
                  final ln = _lines[i];
                  return Padding(
                    padding: EdgeInsets.only(bottom: ln.kind == _TermLineKind.prompt ? 2 : 1),
                    child: Text(
                      ln.text,
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 13,
                        height: 1.4,
                        color: _lineColor(ln.kind),
                        fontWeight: ln.kind == _TermLineKind.prompt ? FontWeight.w600 : FontWeight.w400,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          _buildBottomBar(p),
        ],
      ),
    );
  }

  Widget _buildBottomBar(AppPalette p) {
    final compact = MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom < 300;
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        decoration: const BoxDecoration(
          color: Color(0xFF12141A),
          border: Border(top: BorderSide(color: Color(0xFF27272A))),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!compact) ...[
              SizedBox(
                height: AppLayout.target,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    _keyChip('Ctrl+C', _interrupt, danger: _busy),
                    _keyChip('↑', () => _historyNav(-1)),
                    _keyChip('↓', () => _historyNav(1)),
                    _keyChip('git status', () => _runCommand('git status')),
                    _keyChip('ls', () => _runCommand('ls')),
                    _keyChip('pwd', () => _runCommand('pwd')),
                    _keyChip('Clear', () => setState(() => _lines.clear())),
                  ],
                ),
              ),
              const SizedBox(height: 6),
            ],
            Row(
              children: [
                if (compact)
                  PopupMenuButton<VoidCallback>(
                    tooltip: S.t('快捷键', 'Shortcuts'),
                    icon: const Icon(Icons.keyboard_alt_outlined, color: Colors.white),
                    onSelected: (action) => action(),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: _interrupt, child: const Text('Ctrl+C')),
                      PopupMenuItem(value: () => _historyNav(-1), child: Text(S.t('上一条', 'Previous'))),
                      PopupMenuItem(value: () => _historyNav(1), child: Text(S.t('下一条', 'Next'))),
                      for (final cmd in ['git status', 'ls', 'pwd'])
                        PopupMenuItem(value: () => _runCommand(cmd), child: Text(cmd)),
                    ],
                  ),
                Expanded(
                  child: TextField(
                    controller: _inputCtrl,
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'JetBrainsMono',
                      fontSize: 13,
                    ),
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _runCommand(),
                    decoration: InputDecoration(
                      isDense: true,
                      filled: true,
                      fillColor: const Color(0xFF1A1D26),
                      hintText: S.t('输入命令...', 'Enter command...'),
                      hintStyle: const TextStyle(color: Color(0xFF71717A), fontSize: 13),
                      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: Color(0xFF27272A)),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(color: Color(0xFF27272A)),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  tooltip: _busy ? S.t('中断', 'Interrupt') : S.t('执行', 'Run'),
                  style: IconButton.styleFrom(
                    backgroundColor: _busy ? p.danger : p.brandStart,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _busy ? _interrupt : () => _runCommand(),
                  icon: Icon(_busy ? LucideIcons.square : LucideIcons.cornerDownLeft, size: 17),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _keyChip(String label, VoidCallback onTap, {bool danger = false}) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: Container(
          alignment: Alignment.center,
          constraints: const BoxConstraints(minWidth: AppLayout.target),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: danger ? const Color(0x33EF4444) : const Color(0xFF1C1F2A),
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: danger ? const Color(0xFFEF4444) : const Color(0xFF2E3240)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 13,
              color: danger ? const Color(0xFFFCA5A5) : const Color(0xFFD4D4D8),
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

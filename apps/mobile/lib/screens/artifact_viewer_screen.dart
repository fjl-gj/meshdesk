import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';
import '../services/direct_bridge_client.dart';
import '../widgets/chat_bubble.dart';
import '../widgets/gradient_button.dart';

class ArtifactViewerScreen extends StatefulWidget {
  const ArtifactViewerScreen({
    super.key,
    required this.client,
    required this.sessionId,
    required this.item,
  });

  final DirectBridgeClient client;
  final String sessionId;
  final ArtifactItem item;

  @override
  State<ArtifactViewerScreen> createState() => _ArtifactViewerScreenState();
}

class _ArtifactViewerScreenState extends State<ArtifactViewerScreen> {
  Uint8List? _bytes;
  String? _error;
  bool _loading = false;
  double _progress = 0;

  @override
  void initState() {
    super.initState();
    if (widget.item.kind == 'doc' || widget.item.kind == 'image') {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _progress = 0;
    });
    try {
      final raw = await widget.client.downloadArtifactBytes(
        widget.sessionId,
        widget.item.path,
        onProgress: (r, t) {
          if (mounted && t > 0) setState(() => _progress = r / t);
        },
      );
      if (!mounted) return;
      setState(() {
        _bytes = Uint8List.fromList(raw);
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _saveToDownloads() async {
    if (_bytes == null) await _load();
    final data = _bytes;
    if (data == null || !mounted) return;
    try {
      final dir = Directory('/storage/emulated/0/Download/AntigravityRemote');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final out = File('${dir.path}/${widget.item.name}');
      await out.writeAsBytes(data);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已保存至 Download/AntigravityRemote/${widget.item.name}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('保存失败：$e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.item.name, style: const TextStyle(fontSize: 16)),
        actions: [
          if (widget.item.kind == 'doc' && _bytes != null)
            IconButton(
              tooltip: '复制全文',
              onPressed: () async {
                final text = utf8.decode(_bytes!, allowMalformed: true);
                await Clipboard.setData(ClipboardData(text: text));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制产物内容')),
                );
              },
              icon: const Icon(Icons.copy_rounded),
            ),
          IconButton(
            tooltip: '保存到手机',
            onPressed: _loading ? null : _saveToDownloads,
            icon: const Icon(Icons.download_rounded),
          ),
        ],
      ),
      body: _loading
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LinearProgressIndicator(value: _progress > 0 ? _progress : null),
                    const SizedBox(height: 12),
                    Text(
                      '正在通过 E2EE 安全解密下载 (${widget.item.sizeLabel})...',
                      style: TextStyle(color: p.textSecondary, fontSize: 13),
                    ),
                  ],
                ),
              ),
            )
          : _error != null
              ? Center(child: Text(_error!, style: TextStyle(color: p.danger)))
              : _buildPreview(p),
    );
  }

  Widget _buildPreview(AppPalette p) {
    if (widget.item.kind == 'image' && _bytes != null) {
      return Center(
        child: InteractiveViewer(
          minScale: 0.5,
          maxScale: 5.0,
          child: Image.memory(_bytes!),
        ),
      );
    }
    if (widget.item.kind == 'doc' && _bytes != null) {
      final text = utf8.decode(_bytes!, allowMalformed: true);
      if (widget.item.name.toLowerCase().endsWith('.md')) {
        return Markdown(
          data: text,
          selectable: true,
          padding: const EdgeInsets.all(16),
          styleSheet: buildAppMarkdownStyle(p),
        );
      }
      return SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: SelectableText(
          text,
          style: TextStyle(color: p.textPrimary, fontSize: 13.5, height: 1.55),
        ),
      );
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              widget.item.kind == 'video'
                  ? Icons.play_circle_outline_rounded
                  : Icons.insert_drive_file_outlined,
              size: 64,
              color: p.brandStart,
            ),
            const SizedBox(height: 14),
            Text(
              widget.item.name,
              style: TextStyle(
                color: p.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '大小 ${widget.item.sizeLabel} · 点击下方按钮 E2EE 分片下载到手机',
              style: TextStyle(color: p.textSecondary, fontSize: 13),
            ),
            const SizedBox(height: 20),
            GradientActionButton(
              label: 'E2EE 下载到手机',
              icon: Icons.download_rounded,
              onTap: _saveToDownloads,
            ),
          ],
        ),
      ),
    );
  }
}

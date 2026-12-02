import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.notes,
    required this.apkUrl,
    required this.hasUpdate,
  });

  final String tagName;
  final String notes;
  final String apkUrl;
  final bool hasUpdate;
}

class AppUpdater {
  static const currentVersion = '0.8.0';
  static const repoSlug = 'fjl-gj/meshdesk';
  static const defaultGhProxy = 'https://gh-proxy.org/';
  static const _ch = MethodChannel('com.meshdesk.app/device_info');

  static Future<AppReleaseInfo> checkLatest({bool useMirror = true}) async {
    final resp = await http
        .get(
          Uri.parse('https://api.github.com/repos/$repoSlug/releases/latest'),
          headers: const {'User-Agent': 'meshdesk-android'},
        )
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('检查更新失败 (HTTP ${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final tag = (data['tag_name'] as String? ?? '').trim();
    final notes = (data['body'] as String? ?? '').trim();

    String rawApkUrl =
        'https://github.com/$repoSlug/releases/download/$tag/meshdesk-android-arm64.apk';
    final assets = (data['assets'] as List<dynamic>?) ?? const [];
    for (final raw in assets.whereType<Map<String, dynamic>>()) {
      final name = raw['name'] as String? ?? '';
      if (name.endsWith('.apk')) {
        rawApkUrl = raw['browser_download_url'] as String? ?? rawApkUrl;
        break;
      }
    }

    final finalUrl = useMirror ? '$defaultGhProxy$rawApkUrl' : rawApkUrl;
    return AppReleaseInfo(
      tagName: tag,
      notes: notes.isEmpty ? '包含功能更新与性能优化' : notes,
      apkUrl: finalUrl,
      hasUpdate: _isNewer(tag, currentVersion),
    );
  }

  static Future<void> downloadAndInstall(
    String apkUrl, {
    required void Function(int received, int total) onProgress,
  }) async {
    final cacheDir = await _ch.invokeMethod<String>('getCacheDir');
    if (cacheDir == null || cacheDir.isEmpty) {
      throw Exception('无法获取应用缓存目录');
    }
    final client = http.Client();
    final outFile = File('$cacheDir/meshdesk-update.apk');
    try {
      final req = http.Request('GET', Uri.parse(apkUrl));
      req.headers['User-Agent'] = 'meshdesk-android';
      final resp = await client.send(req).timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) {
        throw Exception('下载失败 (HTTP ${resp.statusCode})');
      }
      final total = resp.contentLength ?? 0;
      var received = 0;
      final sink = outFile.openWrite();
      try {
        await for (final chunk in resp.stream) {
          sink.add(chunk);
          received += chunk.length;
          onProgress(received, total);
        }
      } finally {
        await sink.close();
      }
      await _ch.invokeMethod('installApk', {'path': outFile.path});
    } finally {
      client.close();
    }
  }

  static bool _isNewer(String remoteTag, String localVer) {
    final r = remoteTag.replaceFirst(RegExp(r'^v'), '').split('.');
    final l = localVer.replaceFirst(RegExp(r'^v'), '').split('.');
    for (var i = 0; i < 3; i++) {
      final rv = i < r.length ? int.tryParse(r[i]) ?? 0 : 0;
      final lv = i < l.length ? int.tryParse(l[i]) ?? 0 : 0;
      if (rv != lv) return rv > lv;
    }
    return false;
  }
}

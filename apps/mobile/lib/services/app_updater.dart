import 'dart:convert';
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
  static const currentVersion = '0.5.0';
  static const repoSlug = 'fjl-gj/antigravity-remote-app';
  static const defaultGhProxy = 'https://gh-proxy.org/';

  static Future<AppReleaseInfo> checkLatest({bool useMirror = true}) async {
    final resp = await http
        .get(
          Uri.parse('https://api.github.com/repos/$repoSlug/releases/latest'),
          headers: const {'User-Agent': 'antigravity-remote-android'},
        )
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception('检查更新失败 (HTTP ${resp.statusCode})');
    }
    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    final tag = (data['tag_name'] as String? ?? '').trim();
    final notes = (data['body'] as String? ?? '').trim();

    String rawApkUrl =
        'https://github.com/$repoSlug/releases/download/$tag/antigravity-remote-android-arm64.apk';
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

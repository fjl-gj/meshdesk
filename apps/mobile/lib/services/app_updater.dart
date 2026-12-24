import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/app_strings.dart';

class CachedApkInfo {
  const CachedApkInfo({
    required this.version,
    required this.filePath,
    required this.sizeBytes,
  });

  final String version;
  final String filePath;
  final int sizeBytes;
}

class ReleaseNoteItem {
  const ReleaseNoteItem({
    required this.tag,
    required this.title,
    required this.desc,
  });

  final String tag;
  final String title;
  final String desc;

  factory ReleaseNoteItem.fromJson(Map<String, dynamic> j) => ReleaseNoteItem(
        tag: (j['tag'] as String? ?? '更新').trim(),
        title: (j['title'] as String? ?? '').trim(),
        desc: (j['desc'] as String? ?? '').trim(),
      );
}

class AppReleaseInfo {
  const AppReleaseInfo({
    required this.tagName,
    required this.mobileVersion,
    required this.bridgeVersion,
    required this.relayVersion,
    required this.notes,
    required this.apkUrl,
    required this.hasUpdate,
    this.notesZh = const [],
    this.notesEn = const [],
    this.expectedSize = 0,
    this.expectedSha256,
    this.cachedApkPath,
    this.sourceLabel = '',
  });

  final String tagName;
  final String mobileVersion;
  final String bridgeVersion;
  final String relayVersion;
  final String notes;
  final List<ReleaseNoteItem> notesZh;
  final List<ReleaseNoteItem> notesEn;
  final String apkUrl;
  final bool hasUpdate;
  final int expectedSize;
  final String? expectedSha256;
  final String? cachedApkPath;
  final String sourceLabel;
}

class AppUpdater {
  static const _fallbackVersion =
      String.fromEnvironment('APP_VERSION', defaultValue: '0.10.15');
  static String _resolvedVersion = _fallbackVersion;
  static bool _versionLoaded = false;

  static String get currentVersion => _resolvedVersion;

  static const repoSlug = 'fjl-gj/meshdesk';
  static const defaultGhProxy = 'https://dl.meshdeskai.com/';
  static const fallbackMirrors = <String>[
    'https://dl.meshdeskai.com/',
    'https://gh-proxy.org/',
  ];
  static const _proxyPrefKey = 'meshdesk_gh_proxy';
  static const _ch = MethodChannel('com.meshdesk.app/device_info');
  static const _minApkBytes = 5 * 1024 * 1024;
  static const _cacheTtl = Duration(minutes: 5);

  static AppReleaseInfo? _cachedInfo;
  static DateTime? _cachedAt;

  static AppReleaseInfo? get recentReleaseInfo {
    if (_cachedInfo == null || _cachedAt == null) return null;
    if (DateTime.now().difference(_cachedAt!) > _cacheTtl) return null;
    return _cachedInfo;
  }

  static void invalidateCache() {
    _cachedInfo = null;
    _cachedAt = null;
  }

  /// Default to direct official GitHub in English locales; mirror in Chinese locales.
  static bool get defaultUseMirror => !S.isEn;

  static Future<String> resolveCurrentVersion() async {
    if (_versionLoaded) return _resolvedVersion;
    try {
      final v = await _ch.invokeMethod<String>('getAppVersion');
      if (v != null && v.trim().isNotEmpty) {
        _resolvedVersion = _normVer(v);
      }
    } catch (_) {}
    _versionLoaded = true;
    return _resolvedVersion;
  }

  static Future<String> loadGhProxy() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_proxyPrefKey) ?? defaultGhProxy;
  }

  static Future<void> saveGhProxy(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_proxyPrefKey, value.trim());
  }

  static Future<String?> _getCacheDir() async {
    try {
      return await _ch.invokeMethod<String>('getCacheDir');
    } catch (_) {
      return null;
    }
  }

  static String _normVer(String raw) {
    final s = raw.trim().replaceFirst(RegExp(r'^v'), '').split('+').first;
    final idx = s.indexOf('-');
    return idx > 0 ? s.substring(0, idx) : s;
  }

  static bool isNewer(String remoteTag, String localVer) {
    final r = _normVer(remoteTag).split('.');
    final l = _normVer(localVer).split('.');
    for (var i = 0; i < 3; i++) {
      final rv = i < r.length ? int.tryParse(r[i]) ?? 0 : 0;
      final lv = i < l.length ? int.tryParse(l[i]) ?? 0 : 0;
      if (rv != lv) return rv > lv;
    }
    return false;
  }

  static String cleanReleaseNotes(String raw) {
    final lines = raw
        .replaceAll('\r\n', '\n')
        .split('\n')
        .where((line) {
          final t = line.trim();
          if (t.isEmpty) return true;
          if (RegExp(r'^\*{0,2}Full Changelog\*{0,2}\s*:', caseSensitive: false)
              .hasMatch(t)) {
            return false;
          }
          return true;
        })
        .toList();
    final cleaned = lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
    return cleaned.isEmpty ? '包含功能更新、体验优化与问题修复。' : cleaned;
  }
  static String _normProxy(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '';
    return s.endsWith('/') ? s : '$s/';
  }

  static String _labelForPrefix(String prefix) {
    if (prefix.isEmpty) return 'GitHub Direct';
    final uri = Uri.tryParse(prefix);
    return (uri != null && uri.host.isNotEmpty) ? uri.host : prefix;
  }

  static Future<Map<String, dynamic>?> _fetchManifest(
    String rawUrl,
    String proxyPrefix, {
    Duration timeout = const Duration(seconds: 5),
    bool cacheBust = false,
  }) async {
    final norm = _normProxy(proxyPrefix);
    final bustedRaw = cacheBust
        ? '$rawUrl${rawUrl.contains('?') ? '&' : '?'}t=${DateTime.now().millisecondsSinceEpoch ~/ 1000}'
        : rawUrl;
    final url = norm.isNotEmpty ? '$norm$bustedRaw' : bustedRaw;
    try {
      final resp = await http
          .get(
            Uri.parse(url),
            headers: const {
              'User-Agent': 'meshdesk-android',
              'Cache-Control': 'no-cache',
            },
          )
          .timeout(timeout);
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true));
        if (decoded is Map<String, dynamic>) return decoded;
      }
    } catch (_) {}
    return null;
  }

  static List<ReleaseNoteItem> _parseStructuredList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ReleaseNoteItem.fromJson)
        .where((it) => it.title.isNotEmpty || it.desc.isNotEmpty)
        .toList();
  }

  static List<ReleaseNoteItem> parseReadableNotes(String raw, {required bool english}) {
    final out = <ReleaseNoteItem>[];
    var skipComponentSec = false;
    for (final line in raw.replaceAll('\r\n', '\n').split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      if (t.startsWith('#')) {
        skipComponentSec = t.contains('组件版本') || t.toLowerCase().contains('component version');
        continue;
      }
      if (skipComponentSec) continue;
      if (RegExp(r'^\*{0,2}Full Changelog\*{0,2}\s*:', caseSensitive: false).hasMatch(t)) {
        continue;
      }
      var clean = t
          .replaceFirst(RegExp(r'^[-*•]\s*'), '')
          .replaceAll('**', '')
          .replaceAll('`', '')
          .trim();
      if (clean.isEmpty) continue;
      var tag = english ? 'Update' : '更新';
      final conv = RegExp(r'^(feat|fix|chore|refactor|perf)(\([^)]*\))?:\s*', caseSensitive: false)
          .firstMatch(clean);
      if (conv != null) {
        final kind = conv.group(1)!.toLowerCase();
        tag = kind == 'fix'
            ? (english ? 'Fix' : '修复')
            : (kind == 'feat' ? (english ? 'New' : '新增') : (english ? 'Improve' : '优化'));
        clean = clean.substring(conv.end).trim();
      }
      final parts = clean.split(RegExp(r'[:：]'));
      if (parts.length >= 2 && parts.first.length <= 28) {
        out.add(ReleaseNoteItem(
          tag: tag,
          title: parts.first.trim(),
          desc: parts.sublist(1).join('：').trim(),
        ));
      } else {
        out.add(ReleaseNoteItem(tag: tag, title: clean, desc: ''));
      }
    }
    if (out.isEmpty) {
      out.add(ReleaseNoteItem(
        tag: english ? 'Update' : '更新',
        title: english ? 'Performance & Stability Improvements' : '常规体验优化与问题修复',
        desc: english
            ? 'Includes UI refinements, smoother session switching, and reliability fixes.'
            : '包含交互细节打磨、稳定性提升与已知问题修复。',
      ));
    }
    return out;
  }

  static Future<AppReleaseInfo?> _checkViaMirrorManifest(
    String proxyPrefix, {
    bool cacheBust = false,
  }) async {
    const latestManifest =
        'https://github.com/$repoSlug/releases/latest/download/release-manifest.json';
    final manifest = await _fetchManifest(latestManifest, proxyPrefix, cacheBust: cacheBust);
    final tag = (manifest?['tag'] as String? ?? '').trim();
    if (manifest == null || tag.isEmpty) return null;

    final comps = manifest['components'] as Map<String, dynamic>?;
    final mv = (comps?['mobile'] as Map<String, dynamic>?)?['version'] as String?;
    final bv = (comps?['bridge'] as Map<String, dynamic>?)?['version'] as String?;
    final rv = (comps?['relay'] as Map<String, dynamic>?)?['version'] as String?;
    final mobileVer = (mv != null && mv.trim().isNotEmpty) ? _normVer(mv) : _normVer(tag);
    final bridgeVer = (bv != null && bv.trim().isNotEmpty) ? _normVer(bv) : _normVer(tag);
    final relayVer = (rv != null && rv.trim().isNotEmpty) ? _normVer(rv) : _normVer(tag);

    const apkName = 'meshdesk-android-arm64.apk';
    final mAssets = manifest['assets'] as Map<String, dynamic>?;
    final apkMeta = mAssets?[apkName] as Map<String, dynamic>?;
    final expectedSha = apkMeta?['sha256'] as String?;
    final expectedSize = (apkMeta?['size'] as num?)?.toInt() ?? 0;
    final notes = cleanReleaseNotes(manifest['notes'] as String? ?? '');
    final cl = manifest['changelog'] as Map<String, dynamic>?;
    final zh = _parseStructuredList(cl?['zh']);
    final en = _parseStructuredList(cl?['en']);
    final rawApkUrl =
        'https://github.com/$repoSlug/releases/download/$tag/$apkName';
    final cached =
        await findCachedUpdate(targetVersion: mobileVer, expectedSize: expectedSize, expectedSha256: expectedSha);

    final normPrefix = _normProxy(proxyPrefix);
    return AppReleaseInfo(
      tagName: tag,
      mobileVersion: mobileVer,
      bridgeVersion: bridgeVer,
      relayVersion: relayVer,
      notes: notes,
      notesZh: zh.isNotEmpty ? zh : parseReadableNotes(notes, english: false),
      notesEn: en.isNotEmpty ? en : parseReadableNotes(notes, english: true),
      apkUrl: normPrefix.isNotEmpty ? '$normPrefix$rawApkUrl' : rawApkUrl,
      hasUpdate: isNewer(mobileVer, currentVersion),
      expectedSize: expectedSize,
      expectedSha256: expectedSha,
      cachedApkPath: cached?.filePath,
      sourceLabel: _labelForPrefix(normPrefix),
    );
  }

  static Future<AppReleaseInfo?> _raceManifestCheck(
    List<String> prefixes, {
    bool cacheBust = false,
  }) async {
    final unique = <String>[];
    for (final raw in prefixes) {
      final norm = _normProxy(raw);
      if (!unique.contains(norm)) unique.add(norm);
    }
    if (unique.isEmpty) return null;
    final completer = Completer<AppReleaseInfo?>();
    var remaining = unique.length;
    for (final p in unique) {
      _checkViaMirrorManifest(p, cacheBust: cacheBust).then((info) {
        if (info != null && !completer.isCompleted) {
          completer.complete(info);
          return;
        }
        remaining--;
        if (remaining <= 0 && !completer.isCompleted) {
          completer.complete(null);
        }
      }, onError: (_) {
        remaining--;
        if (remaining <= 0 && !completer.isCompleted) {
          completer.complete(null);
        }
      });
    }
    return completer.future;
  }

  static Future<AppReleaseInfo> checkLatest({
    bool? useMirror,
    String? ghProxy,
    bool forceRefresh = false,
  }) async {
    await resolveCurrentVersion();
    if (!forceRefresh) {
      final memo = recentReleaseInfo;
      if (memo != null) return memo;
    }
    final effectiveMirror = useMirror ?? defaultUseMirror;
    final savedProxy = ghProxy ?? await loadGhProxy();
    final primaryPrefix = effectiveMirror ? _normProxy(savedProxy) : '';

    // Parallel first-win race across custom proxy, backup mirrors & direct GitHub.
    final candidates = effectiveMirror
        ? <String>[
            if (primaryPrefix.isNotEmpty) primaryPrefix,
            ...fallbackMirrors,
            '',
          ]
        : <String>[''];
    final fast = await _raceManifestCheck(candidates, cacheBust: forceRefresh);
    if (fast != null) {
      _cachedInfo = fast;
      _cachedAt = DateTime.now();
      return fast;
    }

    final proxyPrefix = primaryPrefix;

    final resp = await http
        .get(
          Uri.parse('https://api.github.com/repos/$repoSlug/releases/latest'),
          headers: const {'User-Agent': 'meshdesk-android'},
        )
        .timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      throw Exception(S.t(
        '检查更新失败 (HTTP ${resp.statusCode})',
        'Update check failed (HTTP ${resp.statusCode})',
      ));
    }
    final data =
        jsonDecode(utf8.decode(resp.bodyBytes, allowMalformed: true)) as Map<String, dynamic>;
    final tag = (data['tag_name'] as String? ?? '').trim();
    final notes = cleanReleaseNotes(data['body'] as String? ?? '');

    var rawApkUrl =
        'https://github.com/$repoSlug/releases/download/$tag/meshdesk-android-arm64.apk';
    var apkAssetName = 'meshdesk-android-arm64.apk';
    var expectedSize = 0;
    String? manifestUrl;

    final assets = (data['assets'] as List<dynamic>?) ?? const [];
    for (final raw in assets.whereType<Map<String, dynamic>>()) {
      final name = raw['name'] as String? ?? '';
      final dl = raw['browser_download_url'] as String? ?? '';
      if (name.endsWith('.apk') && dl.isNotEmpty) {
        rawApkUrl = dl;
        apkAssetName = name;
        expectedSize = (raw['size'] as num?)?.toInt() ?? 0;
      } else if (name == 'release-manifest.json' && dl.isNotEmpty) {
        manifestUrl = dl;
      }
    }

    var mobileVer = _normVer(tag);
    var bridgeVer = _normVer(tag);
    var relayVer = _normVer(tag);
    var zh = const <ReleaseNoteItem>[];
    var en = const <ReleaseNoteItem>[];
    String? expectedSha;
    if (manifestUrl != null) {
      final manifest = await _fetchManifest(manifestUrl, proxyPrefix);
      final comps = manifest?['components'] as Map<String, dynamic>?;
      final mv = (comps?['mobile'] as Map<String, dynamic>?)?['version'] as String?;
      final bv = (comps?['bridge'] as Map<String, dynamic>?)?['version'] as String?;
      final rv = (comps?['relay'] as Map<String, dynamic>?)?['version'] as String?;
      if (mv != null && mv.trim().isNotEmpty) mobileVer = _normVer(mv);
      if (bv != null && bv.trim().isNotEmpty) bridgeVer = _normVer(bv);
      if (rv != null && rv.trim().isNotEmpty) relayVer = _normVer(rv);
      final cl = manifest?['changelog'] as Map<String, dynamic>?;
      zh = _parseStructuredList(cl?['zh']);
      en = _parseStructuredList(cl?['en']);
      final mAssets = manifest?['assets'] as Map<String, dynamic>?;
      final apkMeta = mAssets?[apkAssetName] as Map<String, dynamic>?;
      expectedSha = apkMeta?['sha256'] as String?;
      final mSize = (apkMeta?['size'] as num?)?.toInt() ?? 0;
      if (mSize > 0) expectedSize = mSize;
    }

    final cached = await findCachedUpdate(targetVersion: mobileVer, expectedSize: expectedSize, expectedSha256: expectedSha);
    final finalUrl = proxyPrefix.isNotEmpty ? '$proxyPrefix$rawApkUrl' : rawApkUrl;
    final result = AppReleaseInfo(
      tagName: tag,
      mobileVersion: mobileVer,
      bridgeVersion: bridgeVer,
      relayVersion: relayVer,
      notes: notes,
      notesZh: zh.isNotEmpty ? zh : parseReadableNotes(notes, english: false),
      notesEn: en.isNotEmpty ? en : parseReadableNotes(notes, english: true),
      apkUrl: finalUrl,
      hasUpdate: isNewer(mobileVer, currentVersion),
      expectedSize: expectedSize,
      expectedSha256: expectedSha,
      cachedApkPath: cached?.filePath,
      sourceLabel: _labelForPrefix(proxyPrefix),
    );
    _cachedInfo = result;
    _cachedAt = DateTime.now();
    return result;
  }
  static Future<CachedApkInfo?> findCachedUpdate({
    String? targetVersion,
    int expectedSize = 0,
    String? expectedSha256,
  }) async {
    await resolveCurrentVersion();
    final cacheDir = await _getCacheDir();
    if (cacheDir == null || cacheDir.isEmpty) return null;
    final dir = Directory(cacheDir);
    if (!await dir.exists()) return null;

    CachedApkInfo? best;
    final pat = RegExp(r'^meshdesk-([0-9]+\.[0-9]+\.[0-9]+)\.apk$');
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty ? '' : entity.uri.pathSegments.last;
      if (name == 'meshdesk-update.apk') {
        try { await entity.delete(); } catch (_) {}
        continue;
      }
      final m = pat.firstMatch(name);
      if (m == null) continue;
      final ver = m.group(1)!;
      if (!isNewer(ver, currentVersion)) {
        try { await entity.delete(); } catch (_) {}
        continue;
      }
      final size = await entity.length();
      if (size < _minApkBytes) continue;
      if (targetVersion != null && _normVer(targetVersion) != ver) continue;
      if (expectedSize > 0 && size != expectedSize) continue;
      final digest = expectedSha256 ?? (_cachedInfo?.mobileVersion == ver ? _cachedInfo?.expectedSha256 : null);
      if (digest != null && digest.isNotEmpty && await _sha256File(entity) != digest.toLowerCase()) continue;
      if (best == null || isNewer(ver, best.version)) {
        best = CachedApkInfo(version: ver, filePath: entity.path, sizeBytes: size);
      }
    }
    return best;
  }

  static Future<void> clearCachedApks() async {
    final cacheDir = await _getCacheDir();
    if (cacheDir == null || cacheDir.isEmpty) return;
    final dir = Directory(cacheDir);
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.isEmpty ? '' : entity.uri.pathSegments.last;
      if (name.startsWith('meshdesk-') &&
          (name.endsWith('.apk') || name.endsWith('.apk.part'))) {
        try { await entity.delete(); } catch (_) {}
      }
    }
  }

  static Future<void> installLocalApk(String path) async {
    await _ch.invokeMethod('installApk', {'path': path});
  }

  static Future<String> _sha256File(File file) async {
    final sink = Sha256().newHashSink();
    await for (final chunk in file.openRead()) {
      sink.add(chunk);
    }
    sink.close();
    final hash = await sink.hash();
    return hash.bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  static Future<String> downloadApk(
    AppReleaseInfo info, {
    required void Function(int received, int total) onProgress,
  }) async {
    final cacheDir = await _getCacheDir();
    if (cacheDir == null || cacheDir.isEmpty) {
      throw Exception(S.t('无法获取应用缓存目录', 'Unable to access app cache directory'));
    }
    final ver = _normVer(info.mobileVersion);
    final finalFile = File('$cacheDir/meshdesk-$ver.apk');
    if (await finalFile.exists()) {
      final sz = await finalFile.length();
      final sizeOk = info.expectedSize > 0 ? sz == info.expectedSize : sz >= _minApkBytes;
      if (sizeOk) {
        if (info.expectedSha256 == null ||
            await _sha256File(finalFile) == info.expectedSha256!.toLowerCase()) {
          onProgress(sz, sz);
          return finalFile.path;
        }
      }
      try { await finalFile.delete(); } catch (_) {}
    }

    final partFile = File('$cacheDir/meshdesk-$ver.apk.part');
    final urls = [info.apkUrl];
    // Switch only to the exact same release asset with a known digest.
    const origin = 'https://github.com/$repoSlug/releases/download/';
    final start = info.apkUrl.indexOf(origin);
    if (start > 0 && (info.expectedSha256?.isNotEmpty ?? false)) {
      urls.add(info.apkUrl.substring(start));
    }
    urls.add(urls.last);
    for (var i = 0; i < urls.length; i++) {
      try {
        return await _downloadAttempt(info, urls[i], finalFile, partFile, onProgress);
      } catch (_) {
        if (i == urls.length - 1) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 300 * (i + 1)));
      }
    }
    throw StateError('No update source');
  }

  static Future<String> _downloadAttempt(
    AppReleaseInfo info, String url, File finalFile, File partFile,
    void Function(int, int) onProgress,
  ) async {
    var resumeFrom = await partFile.exists() ? await partFile.length() : 0;
    if (info.expectedSize > 0 && resumeFrom >= info.expectedSize) {
      resumeFrom = 0;
      try { await partFile.delete(); } catch (_) {}
    }

    final client = http.Client();
    try {
      Future<http.StreamedResponse> sendReq(int offset) {
        final req = http.Request('GET', Uri.parse(url));
        req.headers['User-Agent'] = 'meshdesk-android';
        if (offset > 0) req.headers['Range'] = 'bytes=$offset-';
        return client.send(req).timeout(const Duration(seconds: 25));
      }

      var resp = await sendReq(resumeFrom);
      if (resp.statusCode == 416 && resumeFrom > 0) {
        resumeFrom = 0;
        try { await partFile.delete(); } catch (_) {}
        resp = await sendReq(0);
      }
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        throw Exception(S.t(
          '下载失败 (HTTP ${resp.statusCode})',
          'Download failed (HTTP ${resp.statusCode})',
        ));
      }

      if (resp.statusCode == 206 &&
          !(resp.headers['content-range'] ?? '').startsWith('bytes $resumeFrom-')) {
        if (await partFile.exists()) await partFile.delete();
        throw const FormatException('Invalid download range');
      }
      final isAppend = resp.statusCode == 206 && resumeFrom > 0;
      final startBytes = isAppend ? resumeFrom : 0;
      final respLen = resp.contentLength ?? 0;
      final total = respLen > 0
          ? startBytes + respLen
          : (info.expectedSize > 0 ? info.expectedSize : 0);
      var received = startBytes;
      onProgress(received, total);

      final sink = partFile.openWrite(mode: isAppend ? FileMode.append : FileMode.write);
      try {
        await for (final chunk in resp.stream.timeout(const Duration(seconds: 25))) {
          sink.add(chunk);
          received += chunk.length;
          onProgress(received, total);
        }
      } finally {
        await sink.close();
      }

      if ((total > 0 && received != total) ||
          (info.expectedSize > 0 ? received != info.expectedSize : received < _minApkBytes)) {
        throw Exception(S.t(
          '下载中断，再次点击可继续断点续传',
          'Download interrupted. Tap again to resume.',
        ));
      }
      if (info.expectedSha256 != null && info.expectedSha256!.isNotEmpty) {
        final actual = await _sha256File(partFile);
        if (actual != info.expectedSha256!.toLowerCase()) {
          try { await partFile.delete(); } catch (_) {}
          throw Exception(S.t(
            '安装包校验失败，请重试下载',
            'APK SHA-256 verification failed. Please retry.',
          ));
        }
      }
      if (await finalFile.exists()) {
        try { await finalFile.delete(); } catch (_) {}
      }
      await partFile.rename(finalFile.path);
      return finalFile.path;
    } finally {
      client.close();
    }
  }
}

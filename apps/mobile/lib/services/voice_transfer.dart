import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'cloud_account_service.dart';
import 'native_bridge.dart';

/// Recovery for MeshDesk's authenticated, idempotent endpoint only.
/// A network error is ambiguous: the server may have finished the job.
class VoiceTransfer {
  VoiceTransfer(this.account, this.client, this.active);
  final CloudAccountService account;
  final http.Client client;
  final bool Function() active;

  void _check() {
    if (!active()) throw StateError('Voice operation interrupted');
  }

  static bool _network(Object e) =>
      e is TimeoutException ||
      e is SocketException ||
      e is HttpException ||
      e is http.ClientException;

  // Network restoration wakes a pending backoff. It never starts an additional job.
  Future<void> _wait(int delayMs, {bool wake = true}) async {
    _check();
    final ready = Completer<void>();
    void resume() {
      if (!ready.isCompleted) ready.complete();
    }

    final timer = Timer(Duration(milliseconds: delayMs), resume);
    if (wake) {
      NativeBridge.networkPathNotifier.addListener(resume);
      NativeBridge.networkTransportNotifier.addListener(resume);
    }
    try {
      await ready.future;
    } finally {
      timer.cancel();
      NativeBridge.networkPathNotifier.removeListener(resume);
      NativeBridge.networkTransportNotifier.removeListener(resume);
    }
    _check();
  }

  Future<http.Response> quota({required bool prepare}) async {
    for (var i = 0; ; i++) {
      _check();
      try {
        final r = await account.voiceRequest(client, prepare: prepare);
        if (i == 1 || !const {408, 502, 503, 504}.contains(r.statusCode)) {
          return r;
        }
      } catch (e) {
        if (i == 1 || !_network(e)) rethrow;
      }
      await _wait(350);
    }
  }

  static String? _code(http.Response r) {
    try {
      final parsed = jsonDecode(utf8.decode(r.bodyBytes));
      if (parsed is Map && parsed['code'] is String) return parsed['code'];
    } on FormatException {
      /* A proxy can return HTML instead of JSON. */
    }
    return null;
  }

  // The digest, receipt and provider payload always refer to the original WAV.
  // Only compress when the account server has explicitly advertised support.
  static Future<List<int>> _encode(Uint8List wav) async {
    try {
      final packed = await Isolate.run(() => GZipCodec(level: 1).encode(wav));
      if (packed.length * 10 <= wav.length * 9) return packed;
    } on Exception {
      // Compression is optional, including on devices low on resources.
    }
    return wav;
  }

  Future<http.Response> send(
    Uint8List bytes,
    String id, {
    required void Function() onRecovery,
    bool allowGzip = false,
  }) async {
    final watch = Stopwatch()..start();
    _check();
    final body = allowGzip && bytes.length >= 32000
        ? await _encode(bytes)
        : bytes;
    String? digest;
    var lookup = false;
    var uploads = 0;
    var errors = 0;
    var polls = 0;
    var pending = false;
    while (true) {
      _check();
      if (watch.elapsed > const Duration(seconds: 75)) {
        throw TimeoutException('Voice recovery timed out');
      }
      if (lookup && digest == null) {
        final hash = await Sha256().hash(bytes);
        digest = hash.bytes
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join();
        _check();
      }
      http.Response? response;
      try {
        if (!lookup) uploads++;
        response = await account.voiceRequest(
          client,
          wav: lookup ? null : body,
          gzip: !lookup && !identical(body, bytes),
          requestId: id,
          digest: lookup ? digest : null,
        );
      } catch (e) {
        if (!_network(e)) rethrow;
      }
      _check();
      if (response != null) {
        final status = response.statusCode;
        if (status == 200) return response;
        final code = _code(response);
        if ((status == 202 || status == 409) && code == 'in_progress') {
          if (++polls > 12) return response;
          pending = true;
          onRecovery();
          lookup = true;
          await _wait(850, wake: false);
          continue;
        }
        if (lookup && status == 404 && (code == 'missing' || code == null)) {
          // Older servers have no receipt route. Reuse the same ID for
          // at most one repeat upload. Never replay a known pending job.
          if (pending || uploads >= 2) {
            throw const SocketException('Receipt missing');
          }
          lookup = false;
          continue;
        }
        if (!const {408, 500, 502, 503, 504}.contains(status) || code != null) {
          return response;
        }
      }
      if (++errors > 3) {
        if (response != null) return response;
        throw const SocketException('Voice network unavailable');
      }
      lookup = true;
      onRecovery();
      await _wait((350 << (errors - 1)) + Random().nextInt(150));
    }
  }
}

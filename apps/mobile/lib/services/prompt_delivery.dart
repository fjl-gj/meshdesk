import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/dart.dart';
import 'package:http/http.dart' as http;

import '../models/bridge_models.dart';
import '../models/remote_device.dart';
import 'workspace_identity.dart';

// A client can finalize a request before DNS/TLS. Only release the encrypted
// body when its transport consumes the stream. A late socket from an expired
// dial must never be able to claim the same message.
class _PromptRequest extends http.BaseRequest {
  _PromptRequest(http.Request request, this._claim) : super('POST', request.url) {
    headers.addAll(request.headers);
    contentLength = request.contentLength;
    followRedirects = false;
  }

  final List<int> Function() _claim;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_body());
  }

  Stream<List<int>> _body() async* {
    yield _claim();
  }
}

/// Per-pairing, in-memory diagnostics only. The correlation code is the first
/// six bytes of SHA-256 of the random request nonce. No extra wire fields.
class PromptDelivery {
  PromptDelivery(RemoteDevice host) : _binding = pairingKey(host), _prefix = 'phone.';
  PromptDelivery.image(RemoteDevice host) : _binding = pairingKey(host), _prefix = 'phone.image_';

  static final _logs = <String, List<BridgeDiagLog>>{};
  final String _binding;
  final String _prefix;
  final _clock = Stopwatch()..start();
  String _trace = '';
  bool _handedOff = false;
  bool get handedOff => _handedOff;

  static List<BridgeDiagLog> recent(RemoteDevice host) =>
      List.unmodifiable(_logs[pairingKey(host)] ?? const <BridgeDiagLog>[]);

  void _record(String stage, {bool ok = true}) {
    final entries = _logs.remove(_binding) ?? <BridgeDiagLog>[];
    entries.add(
      BridgeDiagLog(
        at: DateTime.now(),
        action: '$_prefix$stage',
        trace: _trace,
        elapsedMs: _clock.elapsedMilliseconds,
        ok: ok,
      ),
    );
    if (entries.length > 40) entries.removeAt(0);
    _logs[_binding] = entries;
    if (_logs.length > 12) _logs.remove(_logs.keys.first);
  }

  void firstFrame(bool queued) => _record(queued ? 'queued' : 'receipt');
  void lost() => _record('interrupted', ok: false);

  Future<({http.Client client, http.StreamedResponse response})> open(
    http.Request request, {
    required Duration timeout,
    Duration firstDial = const Duration(seconds: 7),
  }) async {
    final nonce = request.headers['X-MeshDesk-Nonce']!;
    final bytes = const DartSha256().hashSync(utf8.encode(nonce)).bytes;
    _trace = bytes.take(6).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final body = request.bodyBytes;
    final deadline = _clock.elapsed + timeout;
    for (var attempt = 1; ; attempt++) {
      final client = http.Client();
      var expired = false;
      final guarded = _PromptRequest(request, () {
        if (expired || _handedOff || _clock.elapsed >= deadline) {
          throw http.ClientException('Expired message connection');
        }
        _handedOff = true;
        _record('body');
        return body;
      });
      _record(attempt == 1 ? 'connect' : 'reconnect');
      try {
        // IOClient returns a narrower IOStreamedResponse future. Normalize
        // it before installing a transport-independent timeout callback.
        final pending = client.send(guarded).then<http.StreamedResponse>((value) => value);
        final response = await pending
            .timeout(
              attempt == 1 ? firstDial : timeout,
              onTimeout: () {
                if (_handedOff) return pending;
                expired = true;
                throw TimeoutException('Message connection timed out');
              },
            )
            .timeout(deadline - _clock.elapsed);
        _record('http_${response.statusCode}', ok: response.statusCode == 200);
        return (client: client, response: response);
      } catch (e) {
        expired = true;
        client.close();
        final transient = e is SocketException || e is HandshakeException || e is TimeoutException;
        final reason = e is TimeoutException
            ? 'timeout'
            : e is HandshakeException
            ? 'tls'
            : e is SocketException
            ? 'socket'
            : 'error';
        _record(_handedOff ? 'after_body_$reason' : 'before_body_$reason', ok: false);
        if (_handedOff || attempt >= 2 || !transient || _clock.elapsed >= deadline) rethrow;
      } finally {
        expired = true;
      }
    }
  }
}

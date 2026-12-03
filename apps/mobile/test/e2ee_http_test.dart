import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:meshdesk_mobile/services/e2ee_http.dart';

void main() {
  test('E2eeHttp.decodeResponse handles non-JSON 404 and 502 gracefully', () async {
    final r404 = await E2eeHttp.decodeResponse(
      resp: http.Response('404 page not found\n', 404),
      sharedKey: 'dummy',
      aad: 'aad',
    );
    expect(r404['error'], contains('404'));

    final r502 = await E2eeHttp.decodeResponse(
      resp: http.Response('<html>502 Bad Gateway</html>', 502),
      sharedKey: 'dummy',
      aad: 'aad',
    );
    expect(r502['error'], contains('502'));

    final rJson = await E2eeHttp.decodeResponse(
      resp: http.Response('{"ok":true,"count":3}', 200),
      sharedKey: 'dummy',
      aad: 'aad',
    );
    expect(rJson['ok'], isTrue);
    expect(rJson['count'], 3);
  });
}

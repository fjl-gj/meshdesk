import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:meshdesk_mobile/models/remote_device.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/services/app_preferences.dart';
import 'package:meshdesk_mobile/services/cloud_account_service.dart';
import 'package:meshdesk_mobile/services/device_repository.dart';
import 'package:meshdesk_mobile/services/relay_repository.dart';
import 'package:meshdesk_mobile/services/link_parser.dart';
import 'package:meshdesk_mobile/services/session_snapshot_cache.dart';
import 'package:meshdesk_mobile/services/vault_preferences.dart';
import 'package:meshdesk_mobile/services/workspace_prefs.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const link = ParsedLink(
    mode: ConnectionMode.directBridge,
    endpoint: 'https://example.invalid',
    suggestedName: 'fixture',
  );
  setUp(() => SharedPreferences.setMockInitialValues({}));
  test('re-pair then restore never duplicates a row or undoes the new key', () async {
    final repo = DeviceRepository();
    await repo.load();
    final old = await repo.addOrUpdateFromParsed(
      link,
      clientDeviceId: 'old',
      sharedKey: 'old-test-key',
    );
    final backup = repo.exportVaultHosts();
    await repo.addOrUpdateFromParsed(link, clientDeviceId: 'new', sharedKey: 'new-test-key');
    expect(await repo.mergeVaultHosts(backup), 0);
    final reload = DeviceRepository();
    await reload.load();
    expect(reload.devices.single.id, old.id);
    expect(reload.devices.single.sharedKey, 'new-test-key');
    expect(
      await reload.mergeVaultHosts([
        {...backup.single, 'baseUrl': 'https://different.invalid'},
      ]),
      1,
    );
    expect(reload.devices.map((d) => d.id).toSet(), hasLength(2));
    await reload.remove(old.id);
    expect(reload.devices.single.endpoint, 'https://different.invalid');
  });
  test('invalid rows are isolated and legacy duplicate ids remain separately removable', () async {
    final valid = RemoteDevice(
      id: 'id',
      name: 'test',
      mode: ConnectionMode.directBridge,
      endpoint: link.endpoint,
      createdAt: DateTime.now(),
    ).toJson();
    SharedPreferences.setMockInitialValues({
      'meshdesk_devices_v1': jsonEncode([
        valid,
        {'name': 'incomplete'},
        valid,
      ]),
    });
    final repo = DeviceRepository();
    await repo.load();
    expect(repo.isLoaded, isTrue);
    expect(repo.skippedDevices, 1);
    expect(repo.devices.map((d) => d.id).toSet(), hasLength(2));
    expect(
      (await SharedPreferences.getInstance()).containsKey('meshdesk_devices_v1_recovery'),
      isTrue,
    );
    SharedPreferences.setMockInitialValues({'meshdesk_devices_v1': '{invalid'});
    final recover = DeviceRepository();
    await recover.load();
    expect(recover.isLoaded, isTrue);
    expect(recover.devices, isEmpty);
  });
  test(
    'a damaged relay does not hide the working entries or create duplicate credentials',
    () async {
      SharedPreferences.setMockInitialValues({
        'meshdesk_relays_v1': jsonEncode([
          {'id': '1', 'url': 'https://relay.invalid'},
          {'id': false},
        ]),
      });
      final repo = RelayRepository();
      await repo.load();
      expect(repo.relays.single.id, '1');
      await repo.mergeFromBridge([
        {'url': 'https://relay.invalid/', 'secret': 'test'},
      ]);
      expect(repo.relays.single.secret, 'test');
      expect(repo.relays.single.id, '1');
    },
  );
  test('watch removal beats stale sync, preferences restored by explicit import', () async {
    final prefs = WorkspacePrefs.instance;
    await prefs.mergeWatchedFromSync(['a']);
    await prefs.toggleWatchSession('a');
    await prefs.mergeWatchedFromSync(['a']);
    expect(prefs.isSessionWatched('a'), isFalse);
    await VaultPreferences.restore({
      'pinnedSessions': ['p'],
      'watched': ['b'],
      'messageLimit': 15,
      'templates': [
        {'id': 't', 'title': 'test', 'prompt': 'fixture'},
      ],
    });
    final data = await VaultPreferences.export();
    expect(data['pinnedSessions'], contains('p'));
    expect(data['watched'], ['b']);
    expect(data['messageLimit'], 15);
    expect((data['templates'] as List).last['id'], 't');
  });
  test('clear caches includes message bodies, never credentials or devices', () async {
    final prefs = await SharedPreferences.getInstance();
    const safe = {
      'meshdesk_cloud_session_token_v1': 'user',
      'meshdesk_devices_v1': '[]',
      'meshdesk_pref_start_tab_v1': 'hosts',
    };
    for (final e in safe.entries) {
      await prefs.setString(e.key, e.value);
    }
    await prefs.setString('meshdesk_draft_demo', 'draft');
    await prefs.setString('meshdesk_sessions_h', '[]');
    await prefs.setString('meshdesk_providers_h', '{}');
    final cache = SessionSnapshotCache.instance;
    await cache.save(
      'demo',
      [ChatMessage(id: 'm', role: 'user', content: 'body', createdAt: DateTime.now())],
      startIndex: 0,
      totalMessages: 1,
      hasMore: false,
    );
    expect(await cache.load('demo'), isNotNull);
    expect(await AppPreferences.instance.clearRuntimeCaches(), 5);
    expect(await cache.load('demo'), isNull);
    expect(prefs.getKeys(), safe.keys.toSet());
  });
  test('vault round trip: empty, cancelled, history, conflict and metadata', () async {
    final service = CloudAccountService.forTest();
    final repo = DeviceRepository();
    await repo.load();
    final d = await repo.addOrUpdateFromParsed(
      link,
      clientDeviceId: 'a',
      sharedKey: 'fixture-secret',
    );
    await repo.togglePin(d.id);
    await repo.rename(d.id, 'fixture', note: 'local note');
    await repo.markConnected(d.id);
    final hosts = repo.exportVaultHosts();
    const pass = 'fixture-only';
    Map<String, dynamic>? blob;
    int writes = 0;
    bool conflict = false;
    http.Response ok(Map data) => http.Response(jsonEncode(data), 200);
    Future<bool> yes(VaultChanges diff) async => true;
    await http.runWithClient(
      () async {
        await service.login('user', 'test');
        await expectLater(service.uploadVault(pass, [], confirm: yes), throwsException);
        expect(
          await service.uploadVault(
            pass,
            hosts,
            confirm: (diff) async {
              expect(diff.added, 1);
              return false;
            },
          ),
          0,
        );
        expect(writes, 0);
        expect(
          await service.uploadVault(pass, hosts, confirm: yes, preferences: {'messageLimit': 15}),
          1,
        );
        expect(service.matchesBackup(hosts), true);
        await expectLater(service.uploadVault(pass, [], confirm: yes), throwsException);
        final updated = [
          {...hosts.first, 'name': 'renamed'},
        ];
        expect(service.matchesBackup(updated), false);
        expect(
          await service.uploadVault(
            pass,
            updated,
            confirm: (diff) async {
              expect(diff.updated, 1);
              expect(diff.removed, 0);
              return true;
            },
          ),
          2,
        );
        final archives = await service.history();
        expect(archives, hasLength(1));
        expect(jsonEncode(archives), isNot(contains('fixture-secret')));
        final old = await service.readVault(pass, archive: archives.single);
        expect(old.version, 1);
        expect(service.vaultVersion, 2);
        final other = DeviceRepository();
        await other.mergeVaultHosts(old.hosts);
        expect(other.devices.single.pinned, isTrue);
        expect(other.devices.single.note, 'local note');
        expect(other.devices.single.lastConnectedAt, isNotNull);
        expect(old.extra['mobilePrefs']['messageLimit'], 15);
        conflict = true;
        await expectLater(service.uploadVault(pass, hosts, confirm: yes), throwsException);
        expect(service.vaultVersion, 2);
        expect(writes, 2);
      },
      () => MockClient((r) async {
        switch (r.url.path.split('/').last) {
          case 'login':
            return ok({'sessionToken': 'test'});
          case 'me':
            return ok({
              'authenticated': true,
              'user': {'id': 'test'},
              'vaultVersion': 0,
            });
          case 'tokens':
            return ok({'tokens': []});
          case 'vault':
            if (r.method == 'GET') return ok({'exists': blob != null, 'vault': blob});
            final data = jsonDecode(r.body);
            if (conflict || data['baseVersion'] != writes) return http.Response('{}', 409);
            writes++;
            blob = {...data, 'version': writes};
            return ok({'version': writes});
          default:
            throw StateError('unmocked');
        }
      }),
    );
  }, timeout: const Timeout(Duration(minutes: 2)));
}

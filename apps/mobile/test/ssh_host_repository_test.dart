import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/models/ssh_host.dart';
import 'package:meshdesk_mobile/services/ssh_host_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('SshHostRepository encrypts and persists SSH host profiles cleanly', () async {
    SharedPreferences.setMockInitialValues({});
    final repo = SshHostRepository.instance;
    repo.resetForTest();
    await repo.ensureLoaded();

    final saved = await repo.upsert(const SshHostProfile(
      id: '',
      name: 'Prod VPS',
      host: 'example.com',
      port: 2222,
      username: 'ubuntu',
      authType: SshAuthType.password,
      secret: 's3cr3t-pass',
    ));
    expect(repo.hosts.length, 1);

    // Ensure raw SharedPreferences does NOT store plaintext password.
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('meshdesk_ssh_hosts_enc_v1') ?? '';
    expect(raw, isNot(contains('s3cr3t-pass')));

    // Reload from encrypted store and verify values match.
    repo.resetForTest();
    await repo.ensureLoaded();
    expect(repo.hosts.length, 1);
    expect(repo.hosts.first.host, 'example.com');
    expect(repo.hosts.first.port, 2222);
    expect(repo.hosts.first.secret, 's3cr3t-pass');

    await repo.remove(saved.id);
    expect(repo.hosts, isEmpty);
  });
}

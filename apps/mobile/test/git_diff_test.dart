import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/widgets/git_diff_viewer.dart';

void main() {
  test('GitStatusSnapshot parses bridge JSON cleanly', () {
    final snap = GitStatusSnapshot.fromJson({
      'isGitRepo': true,
      'branch': 'main',
      'workdir': '/repo',
      'files': [
        {
          'path': 'lib/main.dart',
          'status': 'M',
          'added': 12,
          'deleted': 3,
          'untracked': false,
        },
        {
          'path': 'notes.md',
          'status': '?',
          'added': 0,
          'deleted': 0,
          'untracked': true,
        },
      ],
    });
    expect(snap.isGitRepo, isTrue);
    expect(snap.branch, 'main');
    expect(snap.files.length, 2);
    expect(snap.files.first.added, 12);
    expect(snap.files.last.untracked, isTrue);
  });

  testWidgets('GitDiffViewer renders unified diff without layout error',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: const Scaffold(
          body: GitDiffViewer(
            diff: '--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,2 @@\n-old\n+new\n',
            truncated: true,
          ),
        ),
      ),
    );
    expect(find.text('+new'), findsOneWidget);
    expect(find.text('-old'), findsOneWidget);
  });
}

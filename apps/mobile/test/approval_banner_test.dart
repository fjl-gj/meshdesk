import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/services/approval_center.dart';
import 'package:meshdesk_mobile/widgets/approval_banner.dart';

void main() {
  test('PendingApproval parses JSON cleanly', () {
    final apr = PendingApproval.fromJson({
      'id': 'apr_1',
      'sessionId': 's1',
      'title': 'Danger',
      'reason': '强制递归删除',
      'command': 'rm -rf ./tmp',
      'riskLevel': 'critical',
    });
    expect(apr.id, 'apr_1');
    expect(apr.isCritical, isTrue);
    expect(apr.command, 'rm -rf ./tmp');
  });

  testWidgets('ApprovalBanner renders pending approval card and hides when empty',
      (tester) async {
    ApprovalCenter.instance.setItemsForTest(const [
      PendingApproval(
        id: 'apr_test',
        sessionId: 'sess-1',
        title: '高风险操作',
        reason: '强制推送覆盖远端分支',
        command: 'git push --force origin main',
        riskLevel: 'high',
      ),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light().copyWith(extensions: const [AppPalette.light]),
        home: const Scaffold(body: ApprovalBanner(sessionId: 'sess-1')),
      ),
    );
    expect(find.text('强制推送覆盖远端分支'), findsOneWidget);
    expect(find.text('git push --force origin main'), findsOneWidget);

    ApprovalCenter.instance.setItemsForTest(const []);
    await tester.pump();
    expect(find.text('强制推送覆盖远端分支'), findsNothing);
  });
}

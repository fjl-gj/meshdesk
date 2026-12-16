import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/widgets/cloud_auth_sheet.dart';

void main() {
  testWidgets('CloudAuthSheet renders classic layout and switches modes cleanly on 360px screen', (tester) async {
    AppStrings.instance.setLanguage(AppLanguage.zh);
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showCloudAuthSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('登录 MeshDesk 账号'), findsOneWidget);
    expect(find.text('忘记密码？'), findsOneWidget);
    expect(find.text('立即注册'), findsOneWidget);
    expect(find.byType(ChoiceChip), findsNothing);

    // Inline error on empty submit.
    await tester.tap(find.widgetWithText(ElevatedButton, '登录'));
    await tester.pumpAndSettle();
    expect(find.text('请输入有效的邮箱地址'), findsOneWidget);

    // Switch to register mode.
    await tester.tap(find.text('立即注册'));
    await tester.pumpAndSettle();
    expect(find.text('创建 MeshDesk 账号'), findsOneWidget);
    expect(find.text('获取验证码'), findsOneWidget);
    expect(find.text('返回登录'), findsOneWidget);

    // Switch back to login, then to reset mode.
    await tester.tap(find.text('返回登录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('忘记密码？'));
    await tester.pumpAndSettle();
    expect(find.text('重置账号密码'), findsOneWidget);
    expect(find.text('重置并登录'), findsOneWidget);
  });
}

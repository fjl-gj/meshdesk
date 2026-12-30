import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/l10n/app_strings.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/widgets/agent_portrait.dart';
import 'package:meshdesk_mobile/widgets/create_session_sheet.dart';
import 'package:meshdesk_mobile/widgets/gradient_button.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await AppStrings.instance.setLanguage(AppLanguage.zh);
  });
  const path = r'C:\workspace\projects\long-folder-name\Studio-A\MeshDesk';
  final providers = [
    for (final id in [
      'antigravity',
      'chatgpt',
      'claude',
      'codex',
      'dsh',
      'gemini',
      'opencode',
      'workbuddy',
    ])
      AgentProviderInfo(
        id: id,
        name: id,
        available: true,
        hasCli: true,
        hasDesktop: id == 'antigravity',
        models: const [ModelOption(id: 'qa-local', name: 'QA Local')],
      ),
  ];
  for (final (w, h, scale, keyboard) in [
    (320, 568, 1.0, 249),
    (360, 640, 1.0, 249),
    (360, 640, 1.35, 249),
    (360, 640, 2.0, 265),
    (412, 915, 1.0, 312),
    (640, 360, 1.0, 152),
  ]) {
    for (final dark in [true, false]) {
      testWidgets('new session keeps fields reachable at ${w}x$h, text $scale, dark=$dark', (
        t,
      ) async {
        t.view.devicePixelRatio = 2;
        t.view.physicalSize = Size(w * 2.0, h * 2.0);
        t.view.padding = const FakeViewPadding(top: 48, bottom: 36);
        t.view.viewPadding = const FakeViewPadding(top: 48, bottom: 36);
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(() {
          t.view.reset();
          t.platformDispatcher.clearTextScaleFactorTestValue();
        });
        CreateSessionInput? result;
        await t.pumpWidget(
          MaterialApp(
            theme: dark ? AppTheme.dark() : AppTheme.light(),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => Center(
                  child: TextButton(
                    onPressed: () async {
                      result = await showModalBottomSheet<CreateSessionInput>(
                        context: ctx,
                        useSafeArea: true,
                        isScrollControlled: true,
                        backgroundColor: Colors.transparent,
                        builder: (_) => CreateSessionSheet(
                          providers: providers,
                          defaultWorkdir: path,
                          initialProviderId: 'gemini',
                          recentProjects: const [
                            CreateProjectOption(name: 'MeshDesk', workdir: path),
                          ],
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await t.tap(find.text('Open'));
        await t.pumpAndSettle();
        final action = find.byType(GradientActionButton);
        final label = find.text('使用 Gemini 开始对话');
        expect(t.takeException(), isNull);
        expect(t.getRect(action).bottom, lessThanOrEqualTo(h - 18));
        expect(t.getRect(action).height, greaterThanOrEqualTo(48));
        expect(t.getRect(find.text('新建会话')).top, greaterThanOrEqualTo(24));
        expect(label.hitTestable(), findsOneWidget);
        final toggle = find.text('自定义会话标题');
        expect(toggle.hitTestable(), findsOneWidget);
        if (w == 320 && h == 568) {
          expect(find.textContaining('Studio-A/MeshDesk').hitTestable(), findsOneWidget);
        }
        if (scale == 2) {
          expect(t.widget<GradientActionButton>(action).icon, isNull);
        }
        await t.tap(toggle);
        await t.pumpAndSettle();
        t.view.padding = const FakeViewPadding(top: 48);
        t.view.viewInsets = FakeViewPadding(bottom: keyboard * 2.0);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.byType(AgentPortrait), findsNothing);
        expect(label.hitTestable(), findsOneWidget);
        final field = find.byType(EditableText).last;
        expect(field.hitTestable(), findsOneWidget);
        expect(t.getRect(field).top, greaterThanOrEqualTo(24));
        expect(t.getRect(field).bottom, lessThanOrEqualTo(t.getRect(action).top));
        expect(t.getRect(action).bottom, lessThanOrEqualTo(h - keyboard));
        await t.enterText(field, 'QA107-UI');
        await t.pumpAndSettle();
        await t.tap(label);
        await t.pumpAndSettle();
        expect(result?.title, 'QA107-UI');
        expect(result?.providerId, 'gemini');
        expect(result?.model, 'qa-local');
        expect(result?.originForm, 'cli');
        expect(result?.workdir, path);
        expect(t.takeException(), isNull);
      });
    }
  }
}

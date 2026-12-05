import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/widgets/agent_brand_logo.dart';
import 'package:meshdesk_mobile/widgets/chat_bubble.dart';
import 'package:meshdesk_mobile/widgets/chat_empty_starter.dart';
import 'package:meshdesk_mobile/widgets/floating_dock_bar.dart';
import 'package:meshdesk_mobile/widgets/motion_widgets.dart';
import 'package:meshdesk_mobile/widgets/session_row_tile.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

Widget _wrap(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    theme: AppTheme.light(),
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: disableAnimations),
        child: Scaffold(body: child),
      ),
    ),
  );
}

void main() {
  testWidgets('motion primitives render cleanly and respect disableAnimations', (tester) async {
    await tester.pumpWidget(_wrap(
      const SingleChildScrollView(
        child: Column(
          children: [
            PulsingDot(color: Color(0xFF10B981)),
            ThinkingWaveDots(color: Color(0xFF2563EB)),
            WorkspaceSkeletonList(itemCount: 3),
          ],
        ),
      ),
      disableAnimations: true,
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(PulsingDot), findsOneWidget);
    expect(find.byType(ThinkingWaveDots), findsOneWidget);
    expect(find.byType(WorkspaceSkeletonList), findsOneWidget);
  });

  testWidgets('ChatEmptyStarter displays agent brand and triggers starter prompts', (tester) async {
    String? picked;
    await tester.pumpWidget(_wrap(
      ChatEmptyStarter(
        providerId: 'opencode',
        projectName: 'meshdesk',
        modelName: 'gpt-5',
        onPickPrompt: (p) => picked = p,
      ),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(AgentBrandLogo), findsOneWidget);
    expect(find.text('meshdesk'), findsOneWidget);
    expect(find.textContaining('OpenCode'), findsOneWidget);
    expect(providerShortLabel('opencode'), 'OpenCode');
    expect(providerCompactTag('opencode'), 'OpenCode');

    await tester.tap(find.byIcon(LucideIcons.folderTree));
    await tester.pump();
    expect(picked, isNotNull);
    expect(picked!.isNotEmpty, isTrue);
  });

  testWidgets('ChatBubble shows ThinkingWaveDots when streaming empty and morphs copy chip inline', (tester) async {
    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null);
    });

    final streamingEmpty = ChatMessage(
      id: 's-empty',
      role: 'assistant',
      content: '',
      createdAt: DateTime(2026, 12, 5),
    );
    await tester.pumpWidget(_wrap(
      ListView(children: [ChatBubble(message: streamingEmpty, isStreaming: true)]),
    ));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(ThinkingWaveDots), findsOneWidget);

    final completed = ChatMessage(
      id: 'done-1',
      role: 'assistant',
      content: '已完成任务总结',
      createdAt: DateTime(2026, 12, 5),
    );
    await tester.pumpWidget(_wrap(
      ListView(children: [ChatBubble(message: completed)]),
    ));
    await tester.pumpAndSettle();

    expect(find.byIcon(LucideIcons.copy), findsOneWidget);
    await tester.tap(find.byIcon(LucideIcons.copy));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(copiedText, '已完成任务总结');
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);

    // Flush the 1.8s copy confirmation timer cleanly.
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byIcon(LucideIcons.copy), findsOneWidget);
  });

  testWidgets('FloatingDockBar renders sliding AnimatedAlign pill without overflow', (tester) async {
    int selected = 0;
    await tester.pumpWidget(_wrap(
      StatefulBuilder(
        builder: (context, setState) => Align(
          alignment: Alignment.bottomCenter,
          child: FloatingDockBar(
            currentIndex: selected,
            items: const [
              DockTabItem(
                label: '会话',
                icon: LucideIcons.messageSquare,
                activeIcon: LucideIcons.messageSquare,
                badgeCount: 2,
                badgeTone: DockBadgeTone.active,
              ),
              DockTabItem(
                label: '主机',
                icon: LucideIcons.monitor,
                activeIcon: LucideIcons.monitor,
              ),
              DockTabItem(
                label: '设置',
                icon: LucideIcons.settings,
                activeIcon: LucideIcons.settings,
              ),
            ],
            onSelect: (i) => setState(() => selected = i),
            onScanTap: () {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(AnimatedAlign), findsOneWidget);

    await tester.tap(find.text('主机'));
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(tester.takeException(), isNull);
  });
}

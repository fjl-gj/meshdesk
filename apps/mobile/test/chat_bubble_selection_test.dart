import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meshdesk_mobile/app_theme.dart';
import 'package:meshdesk_mobile/models/bridge_models.dart';
import 'package:meshdesk_mobile/widgets/chat_bubble.dart';

Widget _wrapBubble(Widget child, {ThemeData? theme}) {
  return MaterialApp(
    theme: theme ?? AppTheme.dark(),
    home: Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [child],
      ),
    ),
  );
}

void main() {
  testWidgets('assistant bubble uses SelectionArea without nested SelectableText and renders table/code/file-image safely', (tester) async {
    final msg = ChatMessage(
      id: 'm1',
      role: 'assistant',
      content: '''
# 标题

第一段普通文本，可以自由划选复制。

| 列A | 列B | 说明 |
| --- | --- | --- |
| foo | bar | 超长单元格内容测试不会溢出白屏 |

```dart
final x = 42;
print(x);
```

![本地截图](file:///C:/Users/test/demo.png)
''',
      createdAt: DateTime(2026, 12, 5),
    );

    await tester.pumpWidget(_wrapBubble(ChatBubble(message: msg)));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    final md = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    expect(md.selectable, isFalse);
    expect(find.textContaining('第一段普通文本'), findsOneWidget);
    expect(find.textContaining('final x = 42;'), findsOneWidget);
  });

  testWidgets('user bubble supports SelectionArea and copy chip without long-press hijack', (tester) async {
    final msg = ChatMessage(
      id: 'u1',
      role: 'user',
      content: '这是一条可以长按划选和一键复制的用户消息',
      createdAt: DateTime(2026, 12, 5),
    );

    await tester.pumpWidget(_wrapBubble(ChatBubble(message: msg)));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.byType(SelectableText), findsNothing);
    expect(find.textContaining('这是一条可以长按划选'), findsOneWidget);
  });

  testWidgets('streaming bubble omits SelectionArea and giant message falls back cleanly', (tester) async {
    final streamingMsg = ChatMessage(
      id: 's1',
      role: 'assistant',
      content: '正在输出中...',
      createdAt: DateTime(2026, 12, 5),
    );
    await tester.pumpWidget(_wrapBubble(ChatBubble(message: streamingMsg, isStreaming: true)));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(SelectionArea), findsNothing);

    final giantMsg = ChatMessage(
      id: 'g1',
      role: 'assistant',
      content: List.filled(4500, '0123456789').join(),
      createdAt: DateTime(2026, 12, 5),
    );
    await tester.pumpWidget(_wrapBubble(ChatBubble(message: giantMsg)));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.byType(MarkdownBody), findsNothing);
  });

  test('buildAppMarkdownStyle caches instances per palette', () {
    final d1 = buildAppMarkdownStyle(AppPalette.dark);
    final d2 = buildAppMarkdownStyle(AppPalette.dark);
    final l1 = buildAppMarkdownStyle(AppPalette.light);
    expect(identical(d1, d2), isTrue);
    expect(identical(d1, l1), isFalse);
  });
}

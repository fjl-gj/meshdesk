import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../app_theme.dart';
import '../models/bridge_models.dart';

class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    required this.message,
    this.isStreaming = false,
  });

  final ChatMessage message;
  final bool isStreaming;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final isUser = message.role == 'user';
    final isError = message.role == 'error';

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onLongPress: () async {
          await Clipboard.setData(ClipboardData(text: message.content));
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('已复制消息内容')),
          );
        },
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.of(context).size.width * 0.84,
          ),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          decoration: BoxDecoration(
            gradient: isUser ? p.brandGradient : null,
            color: isUser
                ? null
                : isError
                    ? p.danger.withValues(alpha: 0.14)
                    : p.surface,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(isUser ? 18 : 4),
              bottomRight: Radius.circular(isUser ? 4 : 18),
            ),
            border: isUser
                ? null
                : Border.all(
                    color: isError ? p.danger.withValues(alpha: 0.45) : p.border,
                  ),
          ),
          child: SelectableText(
            isStreaming && message.content.isEmpty
                ? '思考中...'
                : isStreaming
                    ? '${message.content} ▍'
                    : message.content,
            style: TextStyle(
              color: isUser
                  ? Colors.white
                  : isError
                      ? p.danger
                      : p.textPrimary,
              fontSize: 14,
              height: 1.5,
            ),
          ),
        ),
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';
import 'package:shadcn_ui/shadcn_ui.dart';
import '../app_theme.dart';
import '../l10n/app_strings.dart';
import '../models/bridge_models.dart';

/// Returns indices of [messages] whose content or thought contains [query] (case-insensitive).
List<int> matchMessageIndices(List<ChatMessage> messages, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final hits = <int>[];
  for (var i = 0; i < messages.length; i++) {
    final m = messages[i];
    if (m.content.toLowerCase().contains(q) ||
        m.thought.toLowerCase().contains(q)) {
      hits.add(i);
    }
  }
  return hits;
}

/// Formats a session and its loaded messages into a clean shareable Markdown transcript.
String formatTranscriptMarkdown(
  AgentSession session,
  List<ChatMessage> messages,
) {
  final buf = StringBuffer()
    ..writeln('# ${session.title}')
    ..writeln()
    ..writeln('- **Agent**: `${session.providerId}`')
    ..writeln('- **Workspace**: `${session.workdir}`')
    ..writeln()
    ..writeln('---')
    ..writeln();
  for (final m in messages) {
    final roleLabel = m.role == 'user'
        ? 'User'
        : (m.role == 'error' ? 'Error' : 'Assistant');
    buf.writeln('### $roleLabel');
    if (m.thought.trim().isNotEmpty) {
      buf
        ..writeln('<details><summary>Thought</summary>')
        ..writeln()
        ..writeln(m.thought.trim())
        ..writeln('</details>')
        ..writeln();
    }
    buf
      ..writeln(m.content.trim())
      ..writeln();
  }
  return buf.toString().trimRight();
}

class ChatSearchBar extends StatelessWidget {
  const ChatSearchBar({
    super.key,
    required this.controller,
    required this.matchCount,
    required this.activeMatchPos,
    required this.onChanged,
    required this.onPrev,
    required this.onNext,
    required this.onClose,
  });

  final TextEditingController controller;
  final int matchCount;
  final int activeMatchPos;
  final ValueChanged<String> onChanged;
  final VoidCallback onPrev;
  final VoidCallback onNext;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final hasQuery = controller.text.trim().isNotEmpty;
    final counter = !hasQuery
        ? ''
        : (matchCount == 0 ? '0/0' : '${activeMatchPos + 1}/$matchCount');

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
      decoration: BoxDecoration(
        color: p.surface,
        border: Border(bottom: BorderSide(color: p.border)),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.search, size: 15, color: p.textSecondary),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              controller: controller,
              autofocus: true,
              onChanged: onChanged,
              style: TextStyle(color: p.textPrimary, fontSize: 13.5),
              decoration: InputDecoration(
                isDense: true,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(vertical: 6),
                hintText: S.t('搜索当前会话消息...', 'Search messages...'),
                hintStyle: TextStyle(color: p.textSecondary, fontSize: 13),
              ),
            ),
          ),
          if (counter.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Text(
                counter,
                style: TextStyle(
                  color: matchCount > 0 ? p.brandStart : p.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            tooltip: S.t('上一条', 'Previous'),
            onPressed: matchCount > 0 ? onPrev : null,
            icon: const Icon(LucideIcons.chevronUp),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            tooltip: S.t('下一条', 'Next'),
            onPressed: matchCount > 0 ? onNext : null,
            icon: const Icon(LucideIcons.chevronDown),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            tooltip: S.t('关闭搜索', 'Close search'),
            onPressed: onClose,
            icon: const Icon(LucideIcons.x),
          ),
        ],
      ),
    );
  }
}

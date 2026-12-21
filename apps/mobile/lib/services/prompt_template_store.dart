import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../l10n/app_strings.dart';

class PromptTemplate {
  const PromptTemplate({
    required this.id,
    required this.title,
    required this.prompt,
    this.autoSend = true,
  });

  final String id;
  final String title;
  final String prompt;
  final bool autoSend;

  PromptTemplate copyWith({
    String? title,
    String? prompt,
    bool? autoSend,
  }) =>
      PromptTemplate(
        id: id,
        title: title ?? this.title,
        prompt: prompt ?? this.prompt,
        autoSend: autoSend ?? this.autoSend,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'prompt': prompt,
        'autoSend': autoSend,
      };

  factory PromptTemplate.fromJson(Map<String, dynamic> j) => PromptTemplate(
        id: j['id'] as String? ?? '',
        title: j['title'] as String? ?? '',
        prompt: j['prompt'] as String? ?? '',
        autoSend: j['autoSend'] != false,
      );
}

List<PromptTemplate> defaultPromptTemplates() {
  if (S.isEn) {
    return const [
      PromptTemplate(
        id: 'tpl_continue',
        title: 'Continue',
        prompt: 'Continue the remaining steps and summarize changes when done.',
      ),
      PromptTemplate(
        id: 'tpl_review',
        title: 'Code Review',
        prompt: 'Review current workspace changes for bugs, edge cases, and concurrency issues.',
      ),
      PromptTemplate(
        id: 'tpl_tests',
        title: 'Run Tests',
        prompt: 'Run the full test suite and static analysis; fix any failures found.',
      ),
      PromptTemplate(
        id: 'tpl_summary',
        title: 'Summarize',
        prompt: 'Summarize the key changes, impact scope, and open items in a concise checklist.',
      ),
      PromptTemplate(
        id: 'tpl_lint',
        title: 'Fix Lint',
        prompt: 'Run linter/analyzer checks and fix all warnings and errors cleanly.',
      ),
      PromptTemplate(
        id: 'tpl_debug',
        title: 'Debug Error',
        prompt: 'Analyze the latest error and propose a minimal root-cause fix: ',
        autoSend: false,
      ),
    ];
  }
  return const [
    PromptTemplate(
      id: 'tpl_continue',
      title: '继续执行',
      prompt: '继续完成剩余步骤，完成后给出简洁的改动总结。',
    ),
    PromptTemplate(
      id: 'tpl_review',
      title: '代码审查',
      prompt: '请审查当前工作区改动，重点排查逻辑 bug、边界条件和并发安全问题。',
    ),
    PromptTemplate(
      id: 'tpl_tests',
      title: '跑全量测试',
      prompt: '请运行项目全量测试与静态检查，如有失败项请直接定位并修复。',
    ),
    PromptTemplate(
      id: 'tpl_summary',
      title: '总结改动',
      prompt: '请用简洁清单总结当前改动内容、影响范围以及待确认事项。',
    ),
    PromptTemplate(
      id: 'tpl_lint',
      title: '修复 Lint',
      prompt: '请运行静态分析 / Lint 检查并修复全部报错和警告。',
    ),
    PromptTemplate(
      id: 'tpl_debug',
      title: '排查报错',
      prompt: '请根据以下现象定位报错根因并给出最小修复方案：',
      autoSend: false,
    ),
  ];
}

class PromptTemplateStore extends ChangeNotifier {
  PromptTemplateStore._();

  static final PromptTemplateStore instance = PromptTemplateStore._();

  static const _storageKey = 'meshdesk_prompt_templates_v1';

  List<PromptTemplate> _templates = defaultPromptTemplates();
  bool _loaded = false;
  int _seq = 0;

  List<PromptTemplate> get templates => List.unmodifiable(_templates);

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = (jsonDecode(raw) as List<dynamic>)
            .whereType<Map<String, dynamic>>()
            .map(PromptTemplate.fromJson)
            .where((t) => t.title.trim().isNotEmpty && t.prompt.trim().isNotEmpty)
            .toList();
        if (decoded.isNotEmpty) {
          _templates = decoded;
          notifyListeners();
          return;
        }
      }
    } catch (_) {}
    _templates = defaultPromptTemplates();
    notifyListeners();
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _storageKey,
      jsonEncode(_templates.map((e) => e.toJson()).toList()),
    );
  }

  Future<PromptTemplate> add({
    required String title,
    required String prompt,
    bool autoSend = true,
  }) async {
    final item = PromptTemplate(
      id: 'tpl_${DateTime.now().millisecondsSinceEpoch}_${++_seq}',
      title: title.trim(),
      prompt: prompt.trim(),
      autoSend: autoSend,
    );
    _templates = [..._templates, item];
    notifyListeners();
    await _save();
    return item;
  }

  Future<void> update(PromptTemplate updated) async {
    _templates = _templates
        .map((e) => e.id == updated.id ? updated : e)
        .toList();
    notifyListeners();
    await _save();
  }

  Future<void> remove(String id) async {
    _templates = _templates.where((e) => e.id != id).toList();
    notifyListeners();
    await _save();
  }

  Future<void> reorder(int oldIndex, int newIndex) async {
    if (oldIndex < 0 || oldIndex >= _templates.length) return;
    if (newIndex > oldIndex) newIndex--;
    if (newIndex < 0 || newIndex >= _templates.length) return;
    final list = List<PromptTemplate>.from(_templates);
    final moved = list.removeAt(oldIndex);
    list.insert(newIndex, moved);
    _templates = list;
    notifyListeners();
    await _save();
  }

  Future<void> mergeBackup(List<dynamic> rows) async {
    await ensureLoaded();
    final merged = {for (final t in _templates) t.id: t};
    for (final row in rows.whereType<Map<String, dynamic>>()) {
      if (row['id'] is! String || row['title'] is! String || row['prompt'] is! String) continue;
      final t = PromptTemplate.fromJson(row);
      if (t.id.isNotEmpty && t.title.trim().isNotEmpty && t.prompt.trim().isNotEmpty) {
        merged[t.id] = t;
      }
    }
    _templates = merged.values.toList();
    await _save();
    notifyListeners();
  }

  Future<void> resetDefaults() async {
    _templates = defaultPromptTemplates();
    notifyListeners();
    await _save();
  }

  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _templates = defaultPromptTemplates();
  }
}

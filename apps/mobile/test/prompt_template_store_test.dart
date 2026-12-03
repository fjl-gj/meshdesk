import 'package:flutter_test/flutter_test.dart';
import 'package:meshdesk_mobile/services/prompt_template_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('PromptTemplateStore CRUD, reorder and persistence work cleanly', () async {
    SharedPreferences.setMockInitialValues({});
    final store = PromptTemplateStore.instance;
    store.resetForTest();
    await store.ensureLoaded();

    final initialCount = store.templates.length;
    expect(initialCount, greaterThanOrEqualTo(5));

    final added = await store.add(
      title: '发布说明',
      prompt: '请根据最近提交生成简洁 Release Notes',
      autoSend: false,
    );
    expect(store.templates.length, initialCount + 1);
    expect(store.templates.last.autoSend, isFalse);

    await store.update(added.copyWith(title: '更新日志', autoSend: true));
    expect(store.templates.last.title, '更新日志');
    expect(store.templates.last.autoSend, isTrue);

    await store.reorder(store.templates.length - 1, 0);
    expect(store.templates.first.id, added.id);

    // Reload from SharedPreferences to verify persistence.
    store.resetForTest();
    await store.ensureLoaded();
    expect(store.templates.first.title, '更新日志');

    await store.remove(added.id);
    expect(store.templates.any((e) => e.id == added.id), isFalse);

    await store.resetDefaults();
    expect(store.templates.length, initialCount);
  });
}

import 'package:material_ui/material_ui.dart';
import '../l10n/app_strings.dart';
import '../models/remote_device.dart';

class EditDeviceResult {
  const EditDeviceResult({required this.name, this.note});
  final String name;
  final String? note;
}

Future<EditDeviceResult?> showEditDeviceDialog(
  BuildContext context,
  RemoteDevice device,
) {
  final nameCtrl = TextEditingController(text: device.name);
  final noteCtrl = TextEditingController(text: device.note ?? '');

  return showDialog<EditDeviceResult>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(S.t('编辑主机信息', 'Edit Host')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: nameCtrl,
            decoration: InputDecoration(
              labelText: S.t('设备名称', 'Host Name'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: noteCtrl,
            decoration: InputDecoration(
              labelText: S.t('备注（可选）', 'Note (Optional)'),
              border: const OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Text(S.t('取消', 'Cancel')),
        ),
        FilledButton(
          onPressed: () {
            final name = nameCtrl.text.trim();
            if (name.isEmpty) return;
            Navigator.of(ctx).pop(
              EditDeviceResult(name: name, note: noteCtrl.text.trim()),
            );
          },
          child: Text(S.t('保存', 'Save')),
        ),
      ],
    ),
  );
}

import 'package:material_ui/material_ui.dart';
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
      title: const Text('编辑主机信息'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: nameCtrl,
            decoration: const InputDecoration(
              labelText: '设备名称',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: noteCtrl,
            decoration: const InputDecoration(
              labelText: '备注（可选）',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final name = nameCtrl.text.trim();
            if (name.isEmpty) return;
            Navigator.of(ctx).pop(
              EditDeviceResult(name: name, note: noteCtrl.text.trim()),
            );
          },
          child: const Text('保存'),
        ),
      ],
    ),
  );
}

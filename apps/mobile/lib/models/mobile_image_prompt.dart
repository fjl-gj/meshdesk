import '../l10n/app_strings.dart';

/// Keep the model-facing path in the encrypted request, never in the user
/// bubble. Recognize both languages, even after the phone changes locale.
abstract final class MobileImagePrompt {
  static const _zh = '请查看我刚从手机上传的本地图片文件：';
  static const _en = 'Please inspect the local image I just uploaded from mobile: ';
  static const _zhDefault = '请分析图片内容。';
  static const _enDefault = 'Please analyze this image.';
  static final _upload = RegExp(
    r'(?:^|[\\/])\.?meshdesk_uploads[\\/](img_\d+_\d+\.[a-zA-Z0-9]{1,8})$',
  );

  static String build(String path, String text) {
    final prefix = S.t(_zh, _en);
    return text.isEmpty ? '$prefix$path\n${S.t(_zhDefault, _enDefault)}' : '$prefix$path\n\n$text';
  }

  static String caption(String name, String text) {
    final file = name
        .split(RegExp(r'[\\/]'))
        .last
        .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
        .trim();
    final label = S.t('图片', 'Image');
    final title = file.isEmpty ? '[$label]' : '[$label: $file]';
    return text.isEmpty ? title : '$title\n$text';
  }

  static String display(String raw, {String? Function(String)? nameFor, bool title = false}) {
    final prefix = raw.startsWith(_zh)
        ? _zh
        : raw.startsWith(_en)
        ? _en
        : null;
    if (prefix == null) return raw;
    final split = raw.indexOf('\n');
    final path = raw.substring(prefix.length, split == -1 ? raw.length : split).trimRight();
    final upload = _upload.firstMatch(path);
    if (upload == null) {
      // Studio can truncate the generated session title before the filename.
      if (title && path.endsWith('…') && RegExp(r'^(?:[a-zA-Z]:[\\/]|/|\\\\)').hasMatch(path)) {
        return caption('', '');
      }
      return raw;
    }
    var text = split == -1 ? '' : raw.substring(split + 1);
    if (text == _zhDefault || text == _enDefault) {
      text = '';
    } else if (text.startsWith('\n')) {
      text = text.substring(1);
    }
    return caption(nameFor?.call(path) ?? upload[1]!, text);
  }
}

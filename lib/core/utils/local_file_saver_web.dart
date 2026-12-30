// ignore_for_file: avoid_web_libraries_in_flutter, deprecated_member_use
import 'dart:html' as html;
import 'dart:typed_data';

final RegExp _unsafeWebFileNameChars = RegExp(r'[^a-zA-Z0-9._-]');

Future<String?> saveFileBytesLocally({
  required Uint8List bytes,
  required String fileName,
  String mimeType = 'application/octet-stream',
}) async {
  final sanitized = fileName.replaceAll(_unsafeWebFileNameChars, '_');
  final safeName = (sanitized.isEmpty || sanitized == '.' || sanitized == '..')
      ? 'blee_export.bin'
      : sanitized;

  final blob = html.Blob([bytes], mimeType);
  final url = html.Url.createObjectUrlFromBlob(blob);
  final anchor = html.AnchorElement(href: url)
    ..setAttribute('download', safeName)
    ..style.display = 'none';
  html.document.body?.children.add(anchor);
  anchor.click();
  html.document.body?.children.remove(anchor);
  Future<void>.delayed(
    const Duration(seconds: 1),
    () => html.Url.revokeObjectUrl(url),
  );
  return 'Saved to Downloads';
}

import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final RegExp _unsafeFileNameChars = RegExp(r'[^a-zA-Z0-9._-]');

Future<String?> saveFileBytesLocally({
  required Uint8List bytes,
  required String fileName,
  String mimeType = 'application/octet-stream',
}) async {
  Directory? dir;
  if (Platform.isAndroid) {
    dir = await getExternalStorageDirectory();
  } else if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    dir = await getDownloadsDirectory() ??
        await getApplicationDocumentsDirectory();
  } else {
    // iOS
    dir = await getApplicationDocumentsDirectory();
  }
  dir ??= await getApplicationDocumentsDirectory();

  final sanitized = p.basename(fileName).replaceAll(_unsafeFileNameChars, '_');
  final fallbackExt = mimeType == 'image/png' ? '.png' : '.bin';
  var safeFileName = (sanitized.isEmpty ||
          sanitized == '.' ||
          sanitized == '..' ||
          sanitized.startsWith('.'))
      ? 'blee_export_${DateTime.now().millisecondsSinceEpoch}$fallbackExt'
      : sanitized;

  var file = File(p.join(dir.path, safeFileName));
  if (await file.exists()) {
    final stem = p.basenameWithoutExtension(safeFileName);
    final ext = p.extension(safeFileName);
    final ts = DateTime.now().millisecondsSinceEpoch;
    safeFileName = '${stem}_$ts$ext';
    file = File(p.join(dir.path, safeFileName));
  }

  await file.writeAsBytes(bytes, flush: true);
  // Return only the sanitized filename so raw internal filesystem paths are never exposed.
  return safeFileName;
}

import 'dart:typed_data';
import 'local_file_saver_stub.dart'
    if (dart.library.html) 'local_file_saver_web.dart'
    if (dart.library.io) 'local_file_saver_io.dart' as saver;

/// Saves arbitrary binary bytes (e.g. PNG, GPX, JSON) directly to local
/// storage or the browser downloads folder.
/// Returns a user-safe filename or status message on success, or `null` if skipped.
Future<String?> saveFileBytesLocally({
  required Uint8List bytes,
  required String fileName,
  String mimeType = 'application/octet-stream',
}) =>
    saver.saveFileBytesLocally(
      bytes: bytes,
      fileName: fileName,
      mimeType: mimeType,
    );

/// Saves binary PNG image bytes directly to local storage / downloads folder.
/// Delegates to [saveFileBytesLocally] for backward compatibility.
Future<String> saveImageBytesLocally({
  required Uint8List bytes,
  required String fileName,
}) async {
  final saved = await saveFileBytesLocally(
    bytes: bytes,
    fileName: fileName,
    mimeType: 'image/png',
  );
  return saved ?? fileName;
}

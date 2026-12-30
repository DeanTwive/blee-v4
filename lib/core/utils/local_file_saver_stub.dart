import 'dart:typed_data';

Future<String?> saveFileBytesLocally({
  required Uint8List bytes,
  required String fileName,
  String mimeType = 'application/octet-stream',
}) async {
  throw UnsupportedError(
    'Saving files locally is not supported on this platform.',
  );
}

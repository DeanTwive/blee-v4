import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/utils/crash_reporter.dart';

abstract class ICloudflareR2Repository {
  Future<String?> uploadReceiptImage({
    required String userId,
    required String runId,
    required Uint8List imageBytes,
    bool isAnonymous = false,
  });
}

class CloudflareR2Repository implements ICloudflareR2Repository {
  SupabaseClient? _supabase;
  static const String _bucket = 'blee-run-receipts';

  CloudflareR2Repository({SupabaseClient? supabase}) : _supabase = supabase;

  SupabaseClient? get _client {
    if (_supabase != null) return _supabase;
    try {
      _supabase = Supabase.instance.client;
      return _supabase;
    } on AssertionError {
      return null;
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'cloudflare_r2_supabase_client_lookup',
      );
      return null;
    }
  }

  bool _isValidOwnerId(String userId, {required bool isAnonymous}) {
    if (isAnonymous) return false;
    final trimmed = userId.trim();
    return trimmed.isNotEmpty &&
        trimmed != 'anonymous' &&
        trimmed != 'guest';
  }

  String _sanitizeSegment(String value) {
    return value.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  }

  @override
  Future<String?> uploadReceiptImage({
    required String userId,
    required String runId,
    required Uint8List imageBytes,
    bool isAnonymous = false,
  }) async {
    if (!_isValidOwnerId(userId, isAnonymous: isAnonymous) ||
        runId.trim().isEmpty ||
        imageBytes.isEmpty) {
      if (kDebugMode) {
        debugPrint(
          '[CloudflareR2Repository] Rejected receipt upload for unauthenticated/anonymous user or empty payload.',
        );
      }
      return null;
    }

    final client = _client;
    if (client == null) {
      if (kDebugMode) {
        debugPrint(
          '[CloudflareR2Repository] Supabase not initialized, skipping receipt upload',
        );
      }
      return null;
    }

    final safeUserId = _sanitizeSegment(userId);
    final safeRunId = _sanitizeSegment(runId);
    final path = '$safeUserId/$safeRunId.png';

    try {
      // Upload to Supabase Storage (backed by S3/R2-compatible object storage)
      await client.storage.from(_bucket).uploadBinary(
            path,
            imageBytes,
            fileOptions: const FileOptions(
              contentType: 'image/png',
              upsert: true,
            ),
          );

      return client.storage.from(_bucket).getPublicUrl(path);
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'uploadReceiptImage_failed',
      );
      return null;
    }
  }
}

final cloudflareR2RepositoryProvider = Provider<ICloudflareR2Repository>((ref) {
  return CloudflareR2Repository();
});

import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/utils/crash_reporter.dart';
import '../../../core/utils/result.dart';
import '../domain/profile_entity.dart';

abstract interface class IProfileRepository {
  /// Fetches the profile for [uid]. Returns null if not yet created.
  Future<Result<ProfileEntity?>> fetchProfile(String uid);

  /// Creates a default profile if one doesn't exist. Returns the profile.
  Future<Result<ProfileEntity>> ensureProfileExists({
    required String uid,
    required String displayName,
    String? email,
  });

  /// Updates profile fields. Persists locally immediately and upserts to Supabase when available.
  Future<Result<ProfileEntity>> updateProfile({
    required String uid,
    String? displayName,
    String? tier,
    String? identityGoal,
    int? weeklyRhythmTarget,
    bool? onboardingComplete,
  });

  /// Deletes the local cached profile and attempts to delete the Supabase row.
  Future<Result<void>> deleteProfile(String uid);

  /// Streams profile updates, emitting cached local profile immediately for offline cold starts.
  Stream<ProfileEntity?> watchProfile(String uid);
}

class SupabaseProfileRepository implements IProfileRepository {
  static const String _cacheKeyPrefix = 'blee_cached_profile_v1_';
  static const Duration _networkTimeout = Duration(seconds: 8);

  SupabaseClient? _supabase;

  SupabaseProfileRepository({SupabaseClient? client}) : _supabase = client;

  String _cacheKey(String uid) => '$_cacheKeyPrefix$uid';

  SupabaseClient? get _client {
    if (_supabase != null) return _supabase;
    try {
      _supabase = Supabase.instance.client;
      return _supabase;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[SupabaseProfileRepository] Supabase client unavailable: $e');
      }
      return null;
    }
  }

  Future<ProfileEntity?> _loadCachedProfile(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_cacheKey(uid));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return ProfileEntity.fromMap(decoded);
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'profile_cache_load_error',
      );
      return null;
    }
  }

  Future<void> _saveCachedProfile(ProfileEntity profile) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final payload = <String, dynamic>{
        ...profile.toMap(),
        'created_at': profile.createdAt.toIso8601String(),
      };
      await prefs.setString(_cacheKey(profile.id), jsonEncode(payload));
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'profile_cache_save_error',
      );
    }
  }

  Future<void> _deleteCachedProfile(String uid) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cacheKey(uid));
    } catch (e, st) {
      AppCrashReporter.recordError(
        e,
        st,
        reason: 'profile_cache_delete_error',
      );
    }
  }

  String _defaultUsername(String uid) {
    final shortId = (uid.length >= 8 ? uid.substring(0, 8) : uid).toLowerCase();
    return '${shortId}runner';
  }

  @override
  Future<Result<ProfileEntity?>> fetchProfile(String uid) async {
    final cached = await _loadCachedProfile(uid);
    final client = _client;
    if (client == null) {
      if (cached != null) return Success(cached);
      return const Failure('Cloud profile sync is currently unavailable.');
    }

    try {
      final data = await client
          .from('profiles')
          .select()
          .eq('id', uid)
          .maybeSingle()
          .timeout(_networkTimeout);
      if (data == null) return Success(cached);
      final remote = ProfileEntity.fromMap(data);
      await _saveCachedProfile(remote);
      return Success(remote);
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'fetchProfile');
      if (cached != null) {
        return Success(cached);
      }
      return Failure(
        'Unable to load your profile right now. Please try again.',
        raw: e,
      );
    }
  }

  @override
  Future<Result<ProfileEntity>> ensureProfileExists({
    required String uid,
    required String displayName,
    String? email,
  }) async {
    final existing = await fetchProfile(uid);
    // P0-2 Fix: Never fall through and overwrite an existing profile when fetch fails.
    if (existing is Failure<ProfileEntity?>) {
      return Failure(existing.message, raw: existing.raw);
    }
    if (existing is Success<ProfileEntity?> && existing.value != null) {
      return Success(existing.value!);
    }

    final client = _client;
    if (client == null) {
      return const Failure('Cloud profile sync is currently unavailable.');
    }

    try {
      final newProfile = ProfileEntity(
        id: uid,
        displayName: displayName.trim().isNotEmpty ? displayName.trim() : 'Runner',
        username: _defaultUsername(uid),
        email: email,
        createdAt: DateTime.now(),
      );

      await client
          .from('profiles')
          .upsert(
            newProfile.toMap(),
            onConflict: 'id',
            ignoreDuplicates: true,
          )
          .timeout(_networkTimeout);

      await _saveCachedProfile(newProfile);
      return Success(newProfile);
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'ensureProfileExists');
      return Failure(
        'Unable to set up your profile right now. Please try again.',
        raw: e,
      );
    }
  }

  @override
  Future<Result<ProfileEntity>> updateProfile({
    required String uid,
    String? displayName,
    String? tier,
    String? identityGoal,
    int? weeklyRhythmTarget,
    bool? onboardingComplete,
  }) async {
    final cached = await _loadCachedProfile(uid);
    final sanitizedDisplayName =
        displayName != null && displayName.trim().isNotEmpty
            ? displayName.trim()
            : null;

    final base = cached ??
        ProfileEntity(
          id: uid,
          displayName: sanitizedDisplayName ?? 'Runner',
          username: _defaultUsername(uid),
          createdAt: DateTime.now(),
        );

    final localUpdated = base.copyWith(
      displayName: sanitizedDisplayName,
      tier: tier,
      identityGoal: identityGoal,
      weeklyRhythmTarget: weeklyRhythmTarget,
      onboardingComplete: onboardingComplete,
    );

    // Persist locally first so offline onboarding & profile edits always succeed.
    await _saveCachedProfile(localUpdated);

    final client = _client;
    if (client == null) {
      return Success(localUpdated);
    }

    try {
      final payload = <String, dynamic>{
        ...localUpdated.toMap(),
        'updated_at': DateTime.now().toIso8601String(),
      };

      final updated = await client
          .from('profiles')
          .upsert(payload, onConflict: 'id')
          .select()
          .single()
          .timeout(_networkTimeout);

      final remoteProfile = ProfileEntity.fromMap(updated);
      await _saveCachedProfile(remoteProfile);
      return Success(remoteProfile);
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'updateProfile.remoteSync');
      // Return locally persisted profile so runners are never trapped offline.
      return Success(localUpdated);
    }
  }

  @override
  Future<Result<void>> deleteProfile(String uid) async {
    await _deleteCachedProfile(uid);

    final client = _client;
    if (client == null) {
      return const Success(null);
    }

    try {
      await client
          .from('profiles')
          .delete()
          .eq('id', uid)
          .timeout(_networkTimeout);
      return const Success(null);
    } catch (e, st) {
      AppCrashReporter.recordError(e, st, reason: 'deleteProfile');
      return const Success(null);
    }
  }

  @override
  Stream<ProfileEntity?> watchProfile(String uid) {
    late final StreamController<ProfileEntity?> controller;
    StreamSubscription<ProfileEntity?>? remoteSub;
    Timer? initialTimeout;
    var isCancelled = false;

    controller = StreamController<ProfileEntity?>(
      onListen: () async {
        ProfileEntity? latestKnown = await _loadCachedProfile(uid);
        if (isCancelled || controller.isClosed) return;

        var hasEmitted = false;
        if (latestKnown != null) {
          controller.add(latestKnown);
          hasEmitted = true;
        }

        final client = _client;
        if (client == null) {
          if (!hasEmitted && !controller.isClosed) {
            controller.add(null);
          }
          await controller.close();
          return;
        }

        if (!hasEmitted) {
          initialTimeout = Timer(_networkTimeout, () {
            if (!hasEmitted && !isCancelled && !controller.isClosed) {
              hasEmitted = true;
              controller.add(latestKnown);
            }
          });
        }

        try {
          final remoteStream = client
              .from('profiles')
              .stream(primaryKey: ['id'])
              .eq('id', uid)
              .map(
                (rows) => rows.isEmpty ? null : ProfileEntity.fromMap(rows.first),
              )
              .handleError((Object error, StackTrace stackTrace) {
                AppCrashReporter.recordError(
                  error,
                  stackTrace,
                  reason: 'watchProfile.stream',
                );
                initialTimeout?.cancel();
                if (!hasEmitted && !isCancelled && !controller.isClosed) {
                  hasEmitted = true;
                  controller.add(latestKnown);
                }
              });

          remoteSub = remoteStream.listen(
            (remote) async {
              initialTimeout?.cancel();
              if (isCancelled || controller.isClosed) return;
              if (remote != null) {
                latestKnown = remote;
                await _saveCachedProfile(remote);
                if (!isCancelled && !controller.isClosed) {
                  hasEmitted = true;
                  controller.add(remote);
                }
              } else if (latestKnown != null) {
                if (!hasEmitted) {
                  hasEmitted = true;
                  controller.add(latestKnown);
                }
              } else {
                hasEmitted = true;
                controller.add(null);
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              AppCrashReporter.recordError(
                error,
                stackTrace,
                reason: 'watchProfile.onError',
              );
              initialTimeout?.cancel();
              if (!hasEmitted && !isCancelled && !controller.isClosed) {
                hasEmitted = true;
                controller.add(latestKnown);
              }
            },
          );
        } catch (e, st) {
          AppCrashReporter.recordError(e, st, reason: 'watchProfile');
          initialTimeout?.cancel();
          if (!hasEmitted && !isCancelled && !controller.isClosed) {
            hasEmitted = true;
            controller.add(latestKnown);
          }
        }
      },
      onCancel: () async {
        isCancelled = true;
        initialTimeout?.cancel();
        await remoteSub?.cancel();
      },
    );

    return controller.stream;
  }
}

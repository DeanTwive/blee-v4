import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../auth/domain/user_entity.dart';
import '../../auth/presentation/auth_providers.dart';

@immutable
class ClubEntity {
  final String id;
  final String name;
  final String neighborhood;
  final int members;
  final String schedule;
  final String icon;
  final bool isJoined;
  final String description;

  const ClubEntity({
    required this.id,
    required this.name,
    required this.neighborhood,
    required this.members,
    required this.schedule,
    required this.icon,
    required this.isJoined,
    required this.description,
  });

  ClubEntity copyWith({
    bool? isJoined,
    int? members,
  }) {
    return ClubEntity(
      id: id,
      name: name,
      neighborhood: neighborhood,
      members: members ?? this.members,
      schedule: schedule,
      icon: icon,
      isJoined: isJoined ?? this.isJoined,
      description: description,
    );
  }
}

class ClubsNotifier extends Notifier<List<ClubEntity>> {
  static const String _joinedClubsPrefix = 'blee_joined_clubs_v1_';

  static const List<ClubEntity> _baseClubs = [
    ClubEntity(
      id: 'bgc_run_club',
      name: 'BGC Run Club',
      neighborhood: 'Bonifacio High Street',
      members: 620,
      schedule: 'Tue & Thu · 6:30 PM',
      icon: '🏃‍♂️',
      isJoined: false,
      description:
          'The flagship community running collective of Bonifacio Global City. Welcoming all paces from beginner to marathoners.',
    ),
    ClubEntity(
      id: 'high_street_striders',
      name: 'High Street Striders',
      neighborhood: '9th Avenue Amphitheater',
      members: 340,
      schedule: 'Sat · 6:00 AM Sunrise Run',
      icon: '🌅',
      isJoined: false,
      description:
          'Dedicated sunrise runners chasing progressive negative splits and morning endorphins across Taguig.',
    ),
    ClubEntity(
      id: 'ayala_tri',
      name: 'Ayala Tri & Marathoners',
      neighborhood: 'Greenway Park Loop',
      members: 195,
      schedule: 'Sun · 5:30 AM Long Run',
      icon: '⚡',
      isJoined: false,
      description:
          'Long run endurance specialists building aerobic base mileage through the Greenway Park and Lawton corridors.',
    ),
  ];

  String _activeNamespace = 'guest';
  int _generation = 0;

  String _namespaceFor(String? uid) {
    final trimmed = uid?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed == 'anonymous') {
      return 'guest';
    }
    return trimmed;
  }

  List<ClubEntity> _applyJoinedIds(Set<String> joinedIds) {
    return [
      for (final club in _baseClubs)
        if (joinedIds.contains(club.id))
          club.copyWith(isJoined: true, members: club.members + 1)
        else
          club,
    ];
  }

  @override
  List<ClubEntity> build() {
    _activeNamespace = _namespaceFor(ref.read(authStateProvider).value?.id);
    final initialGen = _generation;

    Future.microtask(() {
      if (!ref.mounted) return;
      unawaited(_loadForNamespace(_activeNamespace, expectedGen: initialGen));
    });

    ref.listen<AsyncValue<UserEntity?>>(authStateProvider, (prev, next) {
      if (next.isLoading) return;
      final nextNamespace = _namespaceFor(next.value?.id);
      if (nextNamespace == _activeNamespace) return;

      _activeNamespace = nextNamespace;
      _generation++;
      final gen = _generation;
      state = _baseClubs;
      unawaited(_loadForNamespace(nextNamespace, expectedGen: gen));
    });

    return _baseClubs;
  }

  Future<void> _loadForNamespace(
    String namespace, {
    required int expectedGen,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted ||
          _activeNamespace != namespace ||
          _generation != expectedGen) {
        return;
      }
      final joinedIds =
          (prefs.getStringList('$_joinedClubsPrefix$namespace') ??
                  const <String>[])
              .toSet();
      if (joinedIds.isNotEmpty) {
        state = _applyJoinedIds(joinedIds);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[ClubsNotifier] Prefs load skipped: $e');
      }
    }
  }

  Future<void> _persistJoinedIds(List<ClubEntity> clubs, String namespace) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final joinedIds = [
        for (final club in clubs)
          if (club.isJoined) club.id,
      ];
      await prefs.setStringList('$_joinedClubsPrefix$namespace', joinedIds);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[ClubsNotifier] Prefs save skipped: $e');
      }
    }
  }

  void toggleJoin(String clubId) {
    _generation++;
    final updated = [
      for (final club in state)
        if (club.id == clubId)
          club.copyWith(
            isJoined: !club.isJoined,
            members: club.isJoined ? club.members - 1 : club.members + 1,
          )
        else
          club,
    ];
    state = updated;
    unawaited(_persistJoinedIds(updated, _activeNamespace));
  }
}

final clubsProvider = NotifierProvider<ClubsNotifier, List<ClubEntity>>(
  ClubsNotifier.new,
);

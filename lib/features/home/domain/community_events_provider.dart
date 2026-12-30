import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../auth/domain/user_entity.dart';
import '../../auth/presentation/auth_providers.dart';

DateTime _nextWeekdayTime({
  required int weekday,
  required int hour,
  required int minute,
}) {
  final now = DateTime.now();
  var daysAhead = (weekday - now.weekday + 7) % 7;
  var candidate = DateTime(now.year, now.month, now.day + daysAhead, hour, minute);
  if (!candidate.isAfter(now)) {
    candidate = DateTime(now.year, now.month, now.day + daysAhead + 7, hour, minute);
  }
  return candidate;
}

@immutable
class CommunityEvent {
  final String id;
  final String title;
  final String dateSchedule;
  final String location;
  final String distance;
  final String routeDescription;
  final List<String> paceGroups;
  final int attendeesCount;
  final bool isRsvp;
  final String organizer;
  final String? clubId;
  final DateTime? scheduledAt;

  const CommunityEvent({
    required this.id,
    required this.title,
    required this.dateSchedule,
    required this.location,
    required this.distance,
    required this.routeDescription,
    required this.paceGroups,
    required this.attendeesCount,
    required this.isRsvp,
    required this.organizer,
    this.clubId,
    this.scheduledAt,
  });

  CommunityEvent copyWith({
    bool? isRsvp,
    int? attendeesCount,
    String? clubId,
    DateTime? scheduledAt,
  }) {
    return CommunityEvent(
      id: id,
      title: title,
      dateSchedule: dateSchedule,
      location: location,
      distance: distance,
      routeDescription: routeDescription,
      paceGroups: paceGroups,
      attendeesCount: attendeesCount ?? this.attendeesCount,
      isRsvp: isRsvp ?? this.isRsvp,
      organizer: organizer,
      clubId: clubId ?? this.clubId,
      scheduledAt: scheduledAt ?? this.scheduledAt,
    );
  }
}

class CommunityEventsNotifier extends Notifier<List<CommunityEvent>> {
  static const String _eventRsvpsPrefix = 'blee_event_rsvps_v1_';

  String _activeNamespace = 'guest';
  int _generation = 0;

  String _namespaceFor(String? uid) {
    final trimmed = uid?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed == 'anonymous') {
      return 'guest';
    }
    return trimmed;
  }

  List<CommunityEvent> _buildBaseEvents() {
    return [
      CommunityEvent(
        id: 'bgc_sunrise_run',
        title: 'BGC Saturday Sunrise Run',
        dateSchedule: 'Saturday, 6:00 AM',
        location: 'Bonifacio High Street Amphitheater',
        distance: '5.0 KM',
        routeDescription:
            'Sunrise loop around Bonifacio High Street, Terra 28th Park, and Bonifacio Greenway loop.',
        paceGroups: const [
          'Easy / Walk-Run (7:30+/km)',
          'Pacer (6:30/km)',
          'Strider (5:30/km)',
          'Elite (4:30/km)',
        ],
        attendeesCount: 42,
        isRsvp: false,
        organizer: 'BGC Run Club',
        clubId: 'bgc_run_club',
        scheduledAt: _nextWeekdayTime(
          weekday: DateTime.saturday,
          hour: 6,
          minute: 0,
        ),
      ),
      CommunityEvent(
        id: 'high_street_tempo',
        title: 'High Street Tuesday Tempo',
        dateSchedule: 'Tuesday, 6:30 PM',
        location: '9th Avenue Amphitheater',
        distance: '7.5 KM',
        routeDescription:
            'Progressive tempo laps around the 9th Avenue & 7th Avenue circuit. All paces welcome with guided easy loop option.',
        paceGroups: const [
          'Easy / Walk-Run (7:30+/km)',
          'Pacer (6:15/km)',
          'Strider (5:15/km)',
          'Elite (4:15/km)',
        ],
        attendeesCount: 28,
        isRsvp: false,
        organizer: 'High Street Striders',
        clubId: 'high_street_striders',
        scheduledAt: _nextWeekdayTime(
          weekday: DateTime.tuesday,
          hour: 18,
          minute: 30,
        ),
      ),
    ];
  }

  List<CommunityEvent> _applyRsvpIds(Set<String> rsvpIds) {
    final base = _buildBaseEvents();
    return [
      for (final event in base)
        if (rsvpIds.contains(event.id))
          event.copyWith(
            isRsvp: true,
            attendeesCount: event.attendeesCount + 1,
          )
        else
          event,
    ];
  }

  @override
  List<CommunityEvent> build() {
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
      state = _buildBaseEvents();
      unawaited(_loadForNamespace(nextNamespace, expectedGen: gen));
    });

    return _buildBaseEvents();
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
      final rsvpIds =
          (prefs.getStringList('$_eventRsvpsPrefix$namespace') ??
                  const <String>[])
              .toSet();
      if (rsvpIds.isNotEmpty) {
        state = _applyRsvpIds(rsvpIds);
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[CommunityEventsNotifier] Prefs load skipped: $e');
      }
    }
  }

  Future<void> _persistRsvpIds(
    List<CommunityEvent> events,
    String namespace,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rsvpIds = [
        for (final event in events)
          if (event.isRsvp) event.id,
      ];
      await prefs.setStringList('$_eventRsvpsPrefix$namespace', rsvpIds);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[CommunityEventsNotifier] Prefs save skipped: $e');
      }
    }
  }

  void toggleRsvp(String eventId) {
    _generation++;
    final updated = [
      for (final event in state)
        if (event.id == eventId)
          event.copyWith(
            isRsvp: !event.isRsvp,
            attendeesCount: event.isRsvp
                ? event.attendeesCount - 1
                : event.attendeesCount + 1,
          )
        else
          event,
    ];
    state = updated;
    unawaited(_persistRsvpIds(updated, _activeNamespace));
  }
}

final communityEventsProvider =
    NotifierProvider<CommunityEventsNotifier, List<CommunityEvent>>(
  CommunityEventsNotifier.new,
);

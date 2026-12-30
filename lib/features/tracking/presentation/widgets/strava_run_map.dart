import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_spacing.dart';
import '../../../../core/utils/geo_math.dart';
import '../../domain/run_summary_entity.dart';

/// Strava-style Dark Mode Route Map for live tracking and post-run summaries.
class StravaRunMap extends StatefulWidget {
  final List<BreadcrumbPoint> breadcrumbs;
  final double? currentLatitude;
  final double? currentLongitude;
  final bool isInteractive;
  final bool showLivePuck;
  final Color? routeColor;
  final VoidCallback? onRecenter;
  final EdgeInsets actionButtonsPadding;
  final bool hideStartEndPins;

  const StravaRunMap({
    super.key,
    required this.breadcrumbs,
    this.currentLatitude,
    this.currentLongitude,
    this.isInteractive = true,
    this.showLivePuck = true,
    this.routeColor,
    this.onRecenter,
    this.actionButtonsPadding = const EdgeInsets.all(AppSpacing.md),
    this.hideStartEndPins = false,
  });

  @override
  State<StravaRunMap> createState() => _StravaRunMapState();
}

class _StravaRunMapState extends State<StravaRunMap>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final MapController _mapController;
  late final AnimationController _pulseController;

  // Default fallback location (Manila / Bonifacio Global City running track)
  static const LatLng _defaultCenter = LatLng(14.5507, 121.0494);
  static const Distance _distanceCalc = Distance(calculator: Haversine());
  static const double _maxGapMeters = 300.0;

  // High-contrast inverted dark OSM matrix (>= 3:1 street & label legibility outdoors)
  static const ColorFilter _darkMapColorFilter = ColorFilter.matrix(<double>[
    -0.68, 0, 0, 0, 198,
    0, -0.68, 0, 0, 204,
    0, 0, -0.64, 0, 212,
    0, 0, 0, 1, 0,
  ]);

  // Camera follow & lifecycle state
  bool _isFollowingRunner = true;
  bool _isAppResumed = true;
  bool _isOfflineTiles = false;

  // Cached route geometry — incrementally updated in O(1) on live appends
  final List<List<LatLng>> _cachedSegments = <List<LatLng>>[];
  List<LatLng> _activeSegment = <LatLng>[];
  final List<LatLng> _cachedPoints = <LatLng>[];
  List<Polyline> _cachedPolylines = const [];
  LatLngBounds? _cachedBounds;
  bool _hasSensibleBounds = false;
  LatLng? _lastValidLatLng;
  List<BreadcrumbPoint>? _lastBreadcrumbs;
  BreadcrumbPoint? _lastFirstBreadcrumb;
  BreadcrumbPoint? _lastTailBreadcrumb;
  int _lastBreadcrumbsLength = -1;
  Color? _lastRouteColor;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mapController = MapController();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _recomputeRouteCache();

    // Only center map on live runner coordinate when tracking live;
    // do not override initialCameraFit on post-run summary maps.
    if (widget.showLivePuck) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        try {
          _mapController.move(_currentCenter, 16.0);
        } catch (e) {
          if (kDebugMode) {
            debugPrint('[StravaRunMap] Initial camera move deferred: $e');
          }
        }
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncPulseAnimation();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed != _isAppResumed) {
      _isAppResumed = resumed;
      _syncPulseAnimation();
    }
  }

  @override
  void didUpdateWidget(StravaRunMap oldWidget) {
    super.didUpdateWidget(oldWidget);

    final effectiveColor = widget.routeColor ?? AppColors.primary;
    final breadcrumbsChanged = !identical(widget.breadcrumbs, _lastBreadcrumbs) ||
        widget.breadcrumbs.length != _lastBreadcrumbsLength;
    final colorChanged = _lastRouteColor != effectiveColor;

    if (breadcrumbsChanged) {
      if (_canIncrementalAppend(widget.breadcrumbs)) {
        _appendBreadcrumbIncremental(widget.breadcrumbs.last, effectiveColor);
      } else {
        _recomputeRouteCache();
      }
    } else if (colorChanged) {
      _rebuildPolylines(effectiveColor);
    }

    _syncPulseAnimation();

    if (!widget.showLivePuck || !_isFollowingRunner) return;

    // Smoothly pan camera whenever runner's coordinates update during live tracking
    final lat = widget.currentLatitude ??
        (widget.breadcrumbs.isNotEmpty ? widget.breadcrumbs.last.latitude : null);
    final lng = widget.currentLongitude ??
        (widget.breadcrumbs.isNotEmpty ? widget.breadcrumbs.last.longitude : null);
    final oldLat = oldWidget.currentLatitude ??
        (oldWidget.breadcrumbs.isNotEmpty ? oldWidget.breadcrumbs.last.latitude : null);
    final oldLng = oldWidget.currentLongitude ??
        (oldWidget.breadcrumbs.isNotEmpty ? oldWidget.breadcrumbs.last.longitude : null);

    if (lat != null && lng != null) {
      if (lat != oldLat ||
          lng != oldLng ||
          widget.breadcrumbs.length != oldWidget.breadcrumbs.length) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_isFollowingRunner) return;
          try {
            _mapController.move(
              LatLng(lat, lng),
              _mapController.camera.zoom,
            );
          } catch (e) {
            if (kDebugMode) {
              debugPrint('[StravaRunMap] Live camera pan deferred: $e');
            }
          }
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _mapController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  void _syncPulseAnimation() {
    if (!mounted) return;
    final animationsDisabled = MediaQuery.disableAnimationsOf(context);
    final shouldPulse = _isAppResumed &&
        widget.showLivePuck &&
        widget.isInteractive &&
        !animationsDisabled;
    if (shouldPulse) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    } else {
      if (_pulseController.isAnimating) {
        _pulseController.stop();
      }
    }
  }

  bool _canIncrementalAppend(List<BreadcrumbPoint> incoming) {
    if (_lastBreadcrumbsLength <= 0) return false;
    if (incoming.length != _lastBreadcrumbsLength + 1) return false;
    return incoming.first == _lastFirstBreadcrumb &&
        incoming[_lastBreadcrumbsLength - 1] == _lastTailBreadcrumb;
  }

  void _appendBreadcrumbIncremental(BreadcrumbPoint newest, Color routeColor) {
    _lastBreadcrumbs = widget.breadcrumbs;
    _lastBreadcrumbsLength = widget.breadcrumbs.length;
    _lastTailBreadcrumb = newest;

    if (newest.isRejected ||
        !GeoMath.isValidCoordinate(newest.latitude, newest.longitude)) {
      if (_lastRouteColor != routeColor) {
        _rebuildPolylines(routeColor);
      }
      return;
    }

    final currLL = LatLng(newest.latitude, newest.longitude);
    if (_lastValidLatLng == null) {
      _activeSegment = <LatLng>[currLL];
    } else {
      final distMeters =
          _distanceCalc.as(LengthUnit.Meter, _lastValidLatLng!, currLL);
      if (distMeters > _maxGapMeters) {
        _activeSegment = <LatLng>[currLL];
      } else {
        _activeSegment.add(currLL);
        if (_activeSegment.length == 2) {
          _cachedSegments.add(_activeSegment);
        }
      }
    }

    _lastValidLatLng = currLL;
    _cachedPoints.add(currLL);

    if (_cachedSegments.isNotEmpty) {
      if (_cachedBounds == null) {
        _cachedBounds = LatLngBounds.fromPoints(_cachedPoints);
      } else {
        _cachedBounds!.extend(currLL);
      }
      final b = _cachedBounds!;
      _hasSensibleBounds =
          (b.north - b.south).abs() < 1.0 && (b.east - b.west).abs() < 1.0;
    }

    _rebuildPolylines(routeColor);
  }

  void _recomputeRouteCache() {
    _lastBreadcrumbs = widget.breadcrumbs;
    _lastBreadcrumbsLength = widget.breadcrumbs.length;
    _lastFirstBreadcrumb =
        widget.breadcrumbs.isNotEmpty ? widget.breadcrumbs.first : null;
    _lastTailBreadcrumb =
        widget.breadcrumbs.isNotEmpty ? widget.breadcrumbs.last : null;

    _cachedSegments.clear();
    _activeSegment = <LatLng>[];
    _cachedPoints.clear();
    _lastValidLatLng = null;

    final effectiveColor = widget.routeColor ?? AppColors.primary;

    for (final p in widget.breadcrumbs) {
      if (p.isRejected || !GeoMath.isValidCoordinate(p.latitude, p.longitude)) {
        continue;
      }
      final currLL = LatLng(p.latitude, p.longitude);
      if (_lastValidLatLng == null) {
        _activeSegment = <LatLng>[currLL];
      } else {
        final distMeters =
            _distanceCalc.as(LengthUnit.Meter, _lastValidLatLng!, currLL);
        if (distMeters > _maxGapMeters) {
          _activeSegment = <LatLng>[currLL];
        } else {
          _activeSegment.add(currLL);
          if (_activeSegment.length == 2) {
            _cachedSegments.add(_activeSegment);
          }
        }
      }
      _lastValidLatLng = currLL;
      _cachedPoints.add(currLL);
    }

    if (_cachedSegments.isNotEmpty && _cachedPoints.isNotEmpty) {
      final bounds = LatLngBounds.fromPoints(_cachedPoints);
      _cachedBounds = bounds;
      _hasSensibleBounds = (bounds.north - bounds.south).abs() < 1.0 &&
          (bounds.east - bounds.west).abs() < 1.0;
    } else {
      _cachedBounds = null;
      _hasSensibleBounds = false;
    }

    _rebuildPolylines(effectiveColor);
  }

  /// Builds all 3 glow tiers into a single cached [Polyline] list so FlutterMap
  /// renders the entire route in one [PolylineLayer] pass.
  void _rebuildPolylines(Color effectiveColor) {
    _lastRouteColor = effectiveColor;
    if (_cachedSegments.isEmpty) {
      _cachedPolylines = const [];
      return;
    }

    final haloColor = effectiveColor.withValues(alpha: 0.28);
    final auraColor = effectiveColor.withValues(alpha: 0.65);

    final polylines = <Polyline>[
      for (final seg in _cachedSegments)
        Polyline(
          points: seg,
          strokeWidth: 10.0,
          color: haloColor,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
        ),
      for (final seg in _cachedSegments)
        Polyline(
          points: seg,
          strokeWidth: 6.5,
          color: auraColor,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
        ),
      for (final seg in _cachedSegments)
        Polyline(
          points: seg,
          strokeWidth: 4.0,
          color: effectiveColor,
          strokeCap: StrokeCap.round,
          strokeJoin: StrokeJoin.round,
        ),
    ];

    _cachedPolylines = polylines;
  }

  LatLng get _currentCenter {
    if (widget.currentLatitude != null &&
        widget.currentLongitude != null &&
        GeoMath.isValidCoordinate(
          widget.currentLatitude!,
          widget.currentLongitude!,
        )) {
      return LatLng(widget.currentLatitude!, widget.currentLongitude!);
    }
    if (_cachedPoints.isNotEmpty) {
      return _cachedPoints.last;
    }
    return _defaultCenter;
  }

  void _recenter() {
    if (!_isFollowingRunner) {
      setState(() => _isFollowingRunner = true);
    }
    final center = _currentCenter;
    try {
      _mapController.move(center, 16.5);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[StravaRunMap] Recenter deferred: $e');
      }
    }
    widget.onRecenter?.call();
  }

  void _fitRoute() {
    if (_isFollowingRunner) {
      setState(() => _isFollowingRunner = false);
    }
    final bounds = _cachedBounds;
    if (bounds != null && _cachedPoints.length >= 2) {
      try {
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.all(40),
          ),
        );
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[StravaRunMap] Fit route deferred: $e');
        }
      }
    } else {
      _recenter();
    }
  }

  void _handleTileError(TileImage tile, Object error, StackTrace? stackTrace) {
    if (_isOfflineTiles || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_isOfflineTiles) {
        setState(() => _isOfflineTiles = true);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final segments = _cachedSegments;
    final points = _cachedPoints;
    final bounds = _cachedBounds;
    final currentPos = _currentCenter;
    final hasRoute = segments.isNotEmpty;
    final effectiveColor = widget.routeColor ?? AppColors.primary;
    final bottomInset = widget.actionButtonsPadding.bottom;

    return Stack(
      children: [
        // ── Map Canvas ─────────────────────────────────────────────────────────
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: currentPos,
            initialZoom: 16.0,
            initialCameraFit:
                (!widget.showLivePuck && _hasSensibleBounds && bounds != null)
                    ? CameraFit.bounds(
                        bounds: bounds,
                        padding: const EdgeInsets.all(36),
                      )
                    : null,
            interactionOptions: InteractionOptions(
              flags: widget.isInteractive
                  ? InteractiveFlag.all
                  : InteractiveFlag.none,
            ),
            onPositionChanged: (position, hasGesture) {
              if (hasGesture && _isFollowingRunner) {
                setState(() => _isFollowingRunner = false);
              }
            },
          ),
          children: [
            // Dark Mode Basemap (OpenStreetMap tiles inverted with high-contrast outdoor legibility)
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.blee.blee',
              maxZoom: 19,
              errorTileCallback: _handleTileError,
              tileBuilder: (context, tileWidget, tile) {
                return ColorFiltered(
                  colorFilter: _darkMapColorFilter,
                  child: tileWidget,
                );
              },
            ),

            // Single PolylineLayer containing cached 3-tier athletic glow polylines
            if (_cachedPolylines.isNotEmpty)
              PolylineLayer(polylines: _cachedPolylines),

            // Map Markers: Start Flag, Finish Flag & Live Pulsing Puck
            MarkerLayer(
              markers: [
                // 1. Start Marker (Green Flag/Dot)
                if (!widget.hideStartEndPins &&
                    hasRoute &&
                    segments.first.isNotEmpty)
                  Marker(
                    point: segments.first.first,
                    width: 32,
                    height: 32,
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.success,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.success.withValues(alpha: 0.6),
                            blurRadius: 8,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.play_arrow_rounded,
                          color: Colors.black,
                          size: 18,
                        ),
                      ),
                    ),
                  ),

                // 2. Finish Marker (Shown when stopped/summary, placed at points.last)
                if (!widget.hideStartEndPins &&
                    !widget.showLivePuck &&
                    hasRoute &&
                    points.length > 2)
                  Marker(
                    point: points.last,
                    width: 32,
                    height: 32,
                    child: Container(
                      decoration: BoxDecoration(
                        color: AppColors.routeFinish,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.routeFinish.withValues(alpha: 0.6),
                            blurRadius: 8,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: const Center(
                        child: Icon(
                          Icons.flag_rounded,
                          color: Colors.white,
                          size: 16,
                        ),
                      ),
                    ),
                  ),

                // 3. Current Location Live Pulsing Puck (static inner puck isolated via child + RepaintBoundary)
                if (widget.showLivePuck)
                  Marker(
                    point: currentPos,
                    width: 44,
                    height: 44,
                    child: RepaintBoundary(
                      child: AnimatedBuilder(
                        animation: _pulseController,
                        child: _LivePuckCore(color: effectiveColor),
                        builder: (context, child) {
                          final pulseScale =
                              1.0 + (_pulseController.value * 0.35);
                          final pulseAlpha =
                              0.5 * (1.0 - _pulseController.value);
                          return Stack(
                            alignment: Alignment.center,
                            children: [
                              Transform.scale(
                                scale: pulseScale,
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: effectiveColor.withValues(
                                      alpha: pulseAlpha,
                                    ),
                                  ),
                                ),
                              ),
                              ?child,
                            ],
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),

        // ── Map Vignette Subtle Gradients ──────────────────────────────────────
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: 50,
          child: IgnorePointer(
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.35),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          height: 50,
          child: IgnorePointer(
            child: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.35),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),

        // ── Offline Map Pill & Mandatory OSM Attribution ───────────────────────
        Positioned(
          left: AppSpacing.sm,
          bottom: bottomInset > AppSpacing.md ? bottomInset : AppSpacing.sm,
          child: IgnorePointer(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isOfflineTiles) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                      vertical: AppSpacing.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.surfaceElevated.withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
                      border: Border.all(
                        color: AppColors.warning.withValues(alpha: 0.6),
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.cloud_off_rounded,
                          size: 13,
                          color: AppColors.warning,
                        ),
                        SizedBox(width: AppSpacing.xxs),
                        Text(
                          'Offline map — GPS route active',
                          style: TextStyle(
                            color: AppColors.textPrimary,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xxs),
                ],
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.xs,
                    vertical: AppSpacing.xxxs,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBackground.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(AppSpacing.xxs),
                    border: Border.all(color: AppColors.surfaceBorder),
                  ),
                  child: const Text(
                    '© OpenStreetMap contributors',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),

        // ── Floating Action Buttons (Recenter & Fit Route) ─────────────────────
        if (widget.isInteractive)
          Positioned(
            right: widget.actionButtonsPadding.right,
            bottom: widget.actionButtonsPadding.bottom,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (hasRoute) ...[
                  _MapActionButton(
                    icon: Icons.fit_screen_rounded,
                    tooltip: 'Fit Route',
                    isHighlighted: false,
                    onTap: _fitRoute,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                ],
                _MapActionButton(
                  icon: Icons.my_location_rounded,
                  tooltip: _isFollowingRunner
                      ? 'Recenter'
                      : 'Recenter & Follow Runner',
                  isHighlighted: widget.showLivePuck && !_isFollowingRunner,
                  onTap: _recenter,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _LivePuckCore extends StatelessWidget {
  final Color color;
  const _LivePuckCore({required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.black, width: 2.5),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.6),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Center(
        child: Container(
          width: 6,
          height: 6,
          decoration: const BoxDecoration(
            color: Colors.black,
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}

class _MapActionButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final bool isHighlighted;
  final VoidCallback onTap;

  const _MapActionButton({
    required this.icon,
    required this.tooltip,
    required this.isHighlighted,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
          child: Container(
            width: AppSpacing.minTouchTarget,
            height: AppSpacing.minTouchTarget,
            decoration: BoxDecoration(
              color: isHighlighted
                  ? AppColors.surfaceElevated
                  : AppColors.surfaceElevated.withValues(alpha: 0.92),
              shape: BoxShape.circle,
              border: Border.all(
                color: isHighlighted
                    ? AppColors.primary
                    : AppColors.surfaceBorderLight,
                width: isHighlighted ? 2.0 : 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: isHighlighted
                      ? AppColors.primary.withValues(alpha: 0.3)
                      : Colors.black.withValues(alpha: 0.4),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Icon(
              icon,
              color: isHighlighted ? AppColors.primary : AppColors.textPrimary,
              size: 20,
            ),
          ),
        ),
      ),
    );
  }
}

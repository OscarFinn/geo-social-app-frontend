/// The map's camera controls — the compass/zoom/pitch hold-adjust dials and
/// the recentre button — together with the feel tunables the three dials are
/// configured with.
library;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';

import 'package:geo_social/core/engines/clustering/zoom_radius.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart';
import './camera_control_glyphs.dart';
import './hold_adjust_control.dart';

/// Shared precision-zone table, keyed on pull distance from the press point.
/// The 1x zone has to outrun the rail, so a thumb resting just past it is
/// still at full sensitivity. Tunable.
const _kHoldAdjustZones = [
  HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
  HoldAdjustZone(thresholdPx: 90, multiplier: 0.5, label: '0.5x'),
  HoldAdjustZone(thresholdPx: 180, multiplier: 0.25, label: '0.25x'),
  HoldAdjustZone(thresholdPx: 270, multiplier: 0.125, label: '0.125x'),
];

/// Pitch's full range over logical px's of drag. Tunable.
const _kPitchHoldSensitivity = 60.0 / 120.0;

/// Zoom's full range over logical px's of drag. Tunable.
const _kZoomHoldSensitivity = (kMaxZoom - kMinZoom) / 360.0;

/// One full turn over logical px's of drag. Tunable.
const _kBearingHoldSensitivity = 360.0 / 180.0;

/// Flips per edge so the map's near side follows the finger down.
double _compassBaseSensitivityFor(HoldAdjustSide side) =>
    side == HoldAdjustSide.leftEdge
    ? -_kBearingHoldSensitivity
    : _kBearingHoldSensitivity;

/// An even ruler, deliberately unrelated to the poses a pitch tap cycles
/// through — the rail is a continuous control, where the tap's poses are
/// unevenly spaced. Tunable.
const _kPitchMinorTickValue = 5.0;
const _kPitchMajorTickValue = 20.0;

/// Majors on the whole zoom levels, the grain the tile pyramid steps at.
/// Tunable.
const _kZoomMinorTickValue = 0.25;
const _kZoomMajorTickValue = 1.0;

/// Majors on the compass points, matching the cardinal readout. Tunable.
const _kBearingMinorTickValue = 15.0;
const _kBearingMajorTickValue = 45.0;

final _pitchHoldConfig = HoldAdjustConfig(
  baseSensitivity: _kPitchHoldSensitivity,
  zones: _kHoldAdjustZones,
  range: const ClampedRange(0, 60),
  minorTickValue: _kPitchMinorTickValue,
  majorTickValue: _kPitchMajorTickValue,
);

final _zoomHoldConfig = HoldAdjustConfig(
  baseSensitivity: _kZoomHoldSensitivity,
  zones: _kHoldAdjustZones,
  range: const ClampedRange(kMinZoom, kMaxZoom),
  minorTickValue: _kZoomMinorTickValue,
  majorTickValue: _kZoomMajorTickValue,
);

HoldAdjustConfig _compassHoldConfigFor(HoldAdjustSide side) => HoldAdjustConfig(
  baseSensitivity: _compassBaseSensitivityFor(side),
  zones: _kHoldAdjustZones,
  range: const UnboundedRange(),
  minorTickValue: _kBearingMinorTickValue,
  majorTickValue: _kBearingMajorTickValue,
);

// 8-point compass labels for the bearing readout (e.g. "NW 315°").
const _kCardinalPoints = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];

String _cardinalLabel(double bearingDeg) =>
    _kCardinalPoints[(bearingDeg / 45).round() % 8];

/// The left-edge column of camera controls, positioned within the map
/// screen's [Stack].
///
/// Right-handed production default: the column sits on the left screen edge
/// so the precision pull (toward centre) falls under the thumb's natural
/// resting side. Checked against the rest of that Stack for left-edge
/// collisions: the debug HUD (top, full-width) and the filter/create/profile
/// row (bottom:24, centred, ~55px clear of this column's x=16-56 span at its
/// narrowest) don't overlap it; the pin-placement overlays only ever show
/// while this whole column is hidden (director.locked during that surface).
class CameraControlsColumn extends StatelessWidget {
  const CameraControlsColumn({
    super.key,
    required this.bearingDegrees,
    required this.zoom,
    required this.tiltDegrees,
    required this.onCompassTap,
    required this.onCompassDrag,
    required this.compassHoldStart,
    required this.onZoomTap,
    required this.onZoomDrag,
    required this.zoomHoldStart,
    required this.onPitchTap,
    required this.onPitchDrag,
    required this.pitchHoldStart,
    required this.onRecentre,
    this.side = HoldAdjustSide.leftEdge,
  });

  /// Live camera values the three glyphs paint from.
  final ValueListenable<double> bearingDegrees;
  final ValueListenable<double> zoom;
  final ValueListenable<double> tiltDegrees;

  final VoidCallback onCompassTap;
  final ValueChanged<double> onCompassDrag;
  final double Function() compassHoldStart;

  final VoidCallback onZoomTap;
  final ValueChanged<double> onZoomDrag;
  final double Function() zoomHoldStart;

  final VoidCallback onPitchTap;
  final ValueChanged<double> onPitchDrag;
  final double Function() pitchHoldStart;

  final VoidCallback onRecentre;

  /// Mounting edge — flips the compass drag's direction
  /// ([_compassBaseSensitivityFor]).
  final HoldAdjustSide side;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 16,
      bottom: 100 + MediaQuery.of(context).padding.bottom,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          HoldAdjustControl(
            key: const Key('control-compass'),
            icon: CompassGlyph(bearingDegrees: bearingDegrees),
            side: side,
            onTap: onCompassTap,
            onValueChanged: onCompassDrag,
            valueFormatter: (v) {
              final deg = wrapDegrees(v);
              return '${_cardinalLabel(deg)} ${deg.round()}°';
            },
            // Debug aid while tuning the zone thresholds: shows the active
            // zone and the live pull distance it was selected from. Turn off
            // before shipping.
            showZoneLabel: false,
            config: _compassHoldConfigFor(side),
            getStartValue: compassHoldStart,
          ),
          const SizedBox(height: 12),
          HoldAdjustControl(
            key: const Key('control-zoom'),
            icon: ZoomGlyph(zoom: zoom, minZoom: kMinZoom, maxZoom: kMaxZoom),
            side: side,
            onTap: onZoomTap,
            onValueChanged: onZoomDrag,
            valueFormatter: (v) => 'z${v.toStringAsFixed(1)}',
            showZoneLabel: false,
            config: _zoomHoldConfig,
            getStartValue: zoomHoldStart,
          ),
          const SizedBox(height: 12),
          HoldAdjustControl(
            key: const Key('control-pitch'),
            icon: PitchGlyph(tiltDegrees: tiltDegrees),
            side: side,
            onTap: onPitchTap,
            onValueChanged: onPitchDrag,
            valueFormatter: (v) => '${v.round()}°',
            showZoneLabel: false,
            config: _pitchHoldConfig,
            getStartValue: pitchHoldStart,
          ),
          const SizedBox(height: 12),
          FloatingActionButton.small(
            key: const Key('fab-recentre'),
            heroTag: 'recentre',
            onPressed: onRecentre,
            child: const Icon(Icons.my_location),
          ),
        ],
      ),
    );
  }
}

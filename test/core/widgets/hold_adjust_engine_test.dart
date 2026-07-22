import 'package:flutter_test/flutter_test.dart';
import 'package:geo_social/core/widgets/hold_adjust_engine.dart';

const _zones = [
  HoldAdjustZone(thresholdPx: 0, multiplier: 1.0, label: '1x'),
  HoldAdjustZone(thresholdPx: 80, multiplier: 0.5, label: '0.5x'),
  HoldAdjustZone(thresholdPx: 160, multiplier: 0.25, label: 'fine'),
];

HoldAdjustConfig _config({
  double baseSensitivity = 0.3,
  List<HoldAdjustZone> zones = _zones,
  HoldAdjustRange range = const UnboundedRange(),
  // Large enough that no test not explicitly about tick crossings ever
  // crosses one by accident.
  double minorTickValue = 1e9,
  double majorTickValue = 1e9,
}) => HoldAdjustConfig(
  baseSensitivity: baseSensitivity,
  zones: zones,
  range: range,
  minorTickValue: minorTickValue,
  majorTickValue: majorTickValue,
);

void main() {
  group('HoldAdjustEngine relative mapping', () {
    group('given a single drag event in the base zone', () {
      test('when applied, then value moves by dy * baseSensitivity', () {
        final engine = HoldAdjustEngine(
          config: _config(baseSensitivity: 0.3),
          startValue: 10,
        );

        final event = engine.onDrag(const Offset(0, 20));

        expect(event.value, closeTo(10 + 20 * 0.3, 1e-9));
        expect(engine.value, closeTo(10 + 20 * 0.3, 1e-9));
      });
    });

    group('given a second event after the first', () {
      test('when applied, then only the incremental dy is integrated', () {
        final engine = HoldAdjustEngine(
          config: _config(baseSensitivity: 0.3),
          startValue: 0,
        );

        engine.onDrag(const Offset(0, 20)); // +6
        final second = engine.onDrag(
          const Offset(0, 50),
        ); // +30 total dy, 30 incremental since last=20

        // Second event's incremental dy is 30 (50 - 20), not 50.
        expect(second.value, closeTo(6 + 30 * 0.3, 1e-9));
      });
    });
  });

  group('HoldAdjustEngine per-event integration across zone changes', () {
    group('given a drag that crosses into a finer zone mid-gesture', () {
      test('when the zone changes, then only subsequent events use the new '
          'multiplier — the accumulated value never jumps', () {
        final engine = HoldAdjustEngine(
          config: _config(baseSensitivity: 0.3),
          startValue: 0,
        );

        // First event: 10px of vertical drag at perpendicular 0 (1x zone).
        final first = engine.onDrag(const Offset(0, 10));
        expect(first.value, closeTo(10 * 0.3, 1e-9));
        final valueRightBeforeZoneChange = first.value;

        // Second event: perpendicular crosses into the 0.5x zone
        // (thresholdPx 80), but vertical dy hasn't moved yet (still 10).
        // Crossing the zone boundary alone must not move the value.
        final crossing = engine.onDrag(const Offset(90, 10));
        expect(crossing.zoneChanged, isTrue);
        expect(crossing.value, closeTo(valueRightBeforeZoneChange, 1e-9));

        // Third event: 10 more px of vertical drag, now inside the 0.5x
        // zone — only this increment is scaled by the new multiplier.
        final afterZoneChange = engine.onDrag(const Offset(90, 20));
        expect(
          afterZoneChange.value,
          closeTo(valueRightBeforeZoneChange + 10 * 0.3 * 0.5, 1e-9),
        );
      });
    });

    group('given repeated drag within the same zone', () {
      test('when applied, then zoneChanged is false throughout', () {
        final engine = HoldAdjustEngine(
          config: _config(baseSensitivity: 0.3),
          startValue: 0,
        );

        // The engine seeds its starting zone from perpendicular 0, so an
        // event that stays within that same zone never reports a change.
        final first = engine.onDrag(const Offset(10, 10));
        final second = engine.onDrag(const Offset(15, 30));

        expect(first.zoneChanged, isFalse);
        expect(second.zoneChanged, isFalse);
      });
    });

    group('given the first event itself crosses into a different zone', () {
      test('when applied, then zoneChanged is true on that first event', () {
        final engine = HoldAdjustEngine(
          config: _config(baseSensitivity: 0.3),
          startValue: 0,
        );

        final first = engine.onDrag(const Offset(90, 10));
        expect(first.zoneChanged, isTrue);
      });
    });
  });

  group('HoldAdjustEngine clamp + hard stop', () {
    group('given a clamped range and a drag that overshoots the maximum', () {
      test('when applied, then value clamps and hitHardStop fires once', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            range: const ClampedRange(0, 60),
          ),
          startValue: 50,
        );

        final overshoot = engine.onDrag(
          const Offset(0, 100),
        ); // 50 + 100 -> clamp to 60
        expect(overshoot.value, 60);
        expect(overshoot.hitHardStop, isTrue);

        // Still pinned at the same edge — must not repeat the haptic event.
        final stillPinned = engine.onDrag(const Offset(0, 120));
        expect(stillPinned.value, 60);
        expect(stillPinned.hitHardStop, isFalse);
      });
    });

    group('given the value is pinned at the maximum', () {
      test('when the drag reverses back within range, then hitHardStop can '
          'fire again on a later re-overshoot', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            range: const ClampedRange(0, 60),
          ),
          startValue: 50,
        );

        engine.onDrag(const Offset(0, 100)); // pinned at 60
        final reversed = engine.onDrag(
          const Offset(0, 90),
        ); // dy -10 -> 50, back in range
        expect(reversed.value, 50);
        expect(reversed.hitHardStop, isFalse);

        final reOvershoot = engine.onDrag(
          const Offset(0, 200),
        ); // dy +110 -> overshoot again
        expect(reOvershoot.value, 60);
        expect(reOvershoot.hitHardStop, isTrue);
      });
    });

    group('given a clamped range and a drag that undershoots the minimum', () {
      test('when applied, then value clamps to min and fires once', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            range: const ClampedRange(0, 60),
          ),
          startValue: 5,
        );

        final undershoot = engine.onDrag(const Offset(0, -50));
        expect(undershoot.value, 0);
        expect(undershoot.hitHardStop, isTrue);

        final stillPinned = engine.onDrag(const Offset(0, -80));
        expect(stillPinned.value, 0);
        expect(stillPinned.hitHardStop, isFalse);
      });
    });
  });

  group('wrapDegrees', () {
    group('given a value already within 0-360', () {
      test('when wrapped, then it is unchanged', () {
        expect(wrapDegrees(45), 45);
        expect(wrapDegrees(0), 0);
      });
    });

    group('given a value past a full turn', () {
      test('when wrapped, then it normalises into 0-360', () {
        expect(wrapDegrees(370), closeTo(10, 1e-9));
        expect(wrapDegrees(720), closeTo(0, 1e-9));
      });
    });

    group('given a negative value from spinning the other way', () {
      test('when wrapped, then it normalises into 0-360', () {
        expect(wrapDegrees(-10), closeTo(350, 1e-9));
        expect(wrapDegrees(-370), closeTo(350, 1e-9));
      });
    });
  });

  group('HoldAdjustEngine zone selection by perpendicular distance', () {
    group('given perpendicular distance at each zone boundary', () {
      test('when queried, then the zone with the highest threshold at or '
          'below the distance is selected', () {
        final engine = HoldAdjustEngine(config: _config(), startValue: 0);

        expect(engine.onDrag(const Offset(0, 0)).zone.label, '1x');
        expect(engine.onDrag(const Offset(79, 0)).zone.label, '1x');
        expect(engine.onDrag(const Offset(80, 0)).zone.label, '0.5x');
        expect(engine.onDrag(const Offset(159, 0)).zone.label, '0.5x');
        expect(engine.onDrag(const Offset(160, 0)).zone.label, 'fine');
        expect(engine.onDrag(const Offset(500, 0)).zone.label, 'fine');
      });
    });

    group('given perpendicular distance is negative — pulled the wrong way, '
        'away from the precision direction', () {
      test('when queried, then it resolves to the base zone rather than '
          'also selecting by magnitude', () {
        // The engine has no notion of screen side; a caller orients dx so
        // "toward the thumb's base" is positive. A negative dx here means
        // the drag went the other way, which has no precision meaning.
        final engine = HoldAdjustEngine(config: _config(), startValue: 0);
        expect(engine.onDrag(const Offset(-90, 0)).zone.label, '1x');
        expect(engine.onDrag(const Offset(-500, 0)).zone.label, '1x');
      });
    });
  });

  group('HoldAdjustEngine pull reporting', () {
    group('given a drag with a perpendicular component', () {
      test('when applied, then the event reports the oriented pull that '
          'selected the zone', () {
        final engine = HoldAdjustEngine(config: _config(), startValue: 0);

        expect(engine.onDrag(const Offset(0, 0)).pullPx, 0);
        expect(engine.onDrag(const Offset(143, -20)).pullPx, 143);
        expect(engine.onDrag(const Offset(-90, 0)).pullPx, -90);
      });
    });

    group('given the pull sits exactly on a zone boundary', () {
      test('when applied, then the reported pull matches the threshold that '
          'zone selection used', () {
        final engine = HoldAdjustEngine(config: _config(), startValue: 0);

        final event = engine.onDrag(const Offset(80, 0));
        expect(event.pullPx, 80);
        expect(event.zone.thresholdPx, 80);
      });
    });
  });

  group('HoldAdjustEngine tick crossing', () {
    group('given a single event whose value jumps across several minor '
        'ticks at once, none of them major', () {
      test('when applied, then tickCrossing is minor on that one event — '
          'not a burst, and not missed just because the jump skipped '
          'intermediate ticks', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 0,
        );

        // 0 -> 18 crosses the minor ticks at 5, 10 and 15 (no major, since
        // 20 isn't reached). A naive "index increased by exactly 1" check
        // would miss this entirely.
        final event = engine.onDrag(const Offset(0, 18));
        expect(event.value, 18);
        expect(event.tickCrossing, TickCrossing.minor);
      });
    });

    group('given a single event whose value crosses a major tick', () {
      test('when applied, then tickCrossing is major — the big bump '
          'replaces the little one, not two bumps for one crossing', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 18,
        );

        // 18 -> 22 crosses exactly one minor tick (20), which is also the
        // major tick — the result must be major, not minor.
        final event = engine.onDrag(const Offset(0, 4));
        expect(event.value, 22);
        expect(event.tickCrossing, TickCrossing.major);
      });
    });

    group('given a single event whose value crosses several minor ticks '
        'including a major one among them', () {
      test('when applied, then tickCrossing is major, not minor', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 0,
        );

        // 0 -> 42 crosses minor ticks 5,10,...,40 (eight of them) including
        // the major ticks at 20 and 40 — still a single "major" result.
        final event = engine.onDrag(const Offset(0, 42));
        expect(event.value, 42);
        expect(event.tickCrossing, TickCrossing.major);
      });
    });

    group('given the same total distance split across separate events, one '
        'per boundary', () {
      test('when applied, then each crossing event reports independently', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 0,
        );

        expect(
          engine.onDrag(const Offset(0, 6)).tickCrossing,
          TickCrossing.minor,
        ); // -> 6
        expect(
          engine.onDrag(const Offset(0, 12)).tickCrossing,
          TickCrossing.minor,
        ); // -> 12
        expect(
          engine.onDrag(const Offset(0, 22)).tickCrossing,
          TickCrossing.major,
        ); // -> 22, crosses the 20 major
      });
    });

    group('given a value that crosses a tick boundary forward then back', () {
      test('when applied, then the same boundary re-crosses both times', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 0,
        );

        final forward = engine.onDrag(const Offset(0, 6)); // -> 6, crosses 5
        expect(forward.tickCrossing, TickCrossing.minor);

        final back = engine.onDrag(const Offset(0, 4)); // -> 4, re-crosses 5
        expect(back.tickCrossing, TickCrossing.minor);
      });
    });

    group('given the value is pinned at a hard stop', () {
      test('when further dragged, then it does not keep crossing', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            range: const ClampedRange(0, 60),
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 58,
        );

        // Arrival at the stop legitimately crosses the 60 tick.
        final arrival = engine.onDrag(const Offset(0, 10)); // clamps to 60
        expect(arrival.value, 60);
        expect(arrival.tickCrossing, isNot(TickCrossing.none));

        // Still pinned — the clamped value hasn't actually moved, so there
        // is no new boundary to cross.
        final stillPinned = engine.onDrag(const Offset(0, 20));
        expect(stillPinned.value, 60);
        expect(stillPinned.tickCrossing, TickCrossing.none);
      });
    });

    group('given a hard stop that also sits exactly on a major tick '
        '(as pitch\'s 60° does by construction)', () {
      test('when the drag arrives there, then the engine honestly reports '
          'both hitHardStop and tickCrossing.major on the same event — the '
          'widget layer, not the engine, decides which haptic wins', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            range: const ClampedRange(0, 60),
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 55,
        );

        final arrival = engine.onDrag(const Offset(0, 10)); // clamps to 60
        expect(arrival.value, 60);
        expect(arrival.hitHardStop, isTrue);
        expect(arrival.tickCrossing, TickCrossing.major);
      });
    });

    group('given a non-zero startValue', () {
      test('when applied, then tick tracking baselines from it rather than '
          'assuming a start of zero', () {
        final engine = HoldAdjustEngine(
          config: _config(
            baseSensitivity: 1.0,
            minorTickValue: 5,
            majorTickValue: 20,
          ),
          startValue: 23, // already past the 20 line — baseline index 4
        );

        // 23 -> 24 stays within the same 20-25 band as the start value.
        // A buggy baseline of 0 would wrongly cross here (index 0 -> 4).
        final first = engine.onDrag(const Offset(0, 1));
        expect(first.value, 24);
        expect(first.tickCrossing, TickCrossing.none);

        // 24 -> 26 genuinely crosses the 25 minor line.
        final second = engine.onDrag(const Offset(0, 3));
        expect(second.value, 26);
        expect(second.tickCrossing, TickCrossing.minor);
      });
    });
  });

  group('ribbonLayoutFor', () {
    group('given an unbounded range', () {
      test('when computed, then ticks span the full extent anchored to '
          'absolute value multiples, majors are flagged correctly, and '
          'there are no end stops', () {
        final layout = ribbonLayoutFor(
          value: 0,
          baseSensitivity: 1.0,
          minorTickValue: 20,
          majorTickValue: 40,
          centreY: 100,
          extentPx: 200,
          range: const UnboundedRange(),
        );

        expect(layout.endStops, isEmpty);
        expect(layout.ticks.map((t) => t.value), [
          -100.0,
          -80.0,
          -60.0,
          -40.0,
          -20.0,
          0.0,
          20.0,
          40.0,
          60.0,
          80.0,
          100.0,
        ]);

        bool isMajorAt(double v) =>
            layout.ticks.firstWhere((t) => t.value == v).isMajor;
        expect(isMajorAt(0), isTrue);
        expect(isMajorAt(40), isTrue);
        expect(isMajorAt(80), isTrue);
        expect(isMajorAt(20), isFalse);
        expect(isMajorAt(60), isFalse);
      });
    });

    group('given a drag that started at pitch 13°', () {
      test('when computed, then the needle sits visibly between the 10 and '
          '15 minor ticks', () {
        final layout = ribbonLayoutFor(
          value: 13,
          baseSensitivity: 1.0,
          minorTickValue: 5,
          majorTickValue: 20,
          centreY: 100,
          extentPx: 200,
          range: const UnboundedRange(),
        );

        final tick10 = layout.ticks.firstWhere((t) => t.value == 10.0);
        final tick15 = layout.ticks.firstWhere((t) => t.value == 15.0);

        // y(v) = centreY + (value - v) / baseSensitivity: the 10 tick sits
        // below the needle (13 > 10) and the 15 tick sits above it
        // (13 < 15) — the needle itself is fixed at centreY.
        expect(tick10.y, greaterThan(100));
        expect(tick15.y, lessThan(100));
      });
    });

    group('given a clamped range, ticks whose value falls outside the '
        'bounds', () {
      test('when computed, then they are excluded', () {
        final layout = ribbonLayoutFor(
          value: 30,
          baseSensitivity: 1.0,
          minorTickValue: 20,
          majorTickValue: 40,
          centreY: 100,
          extentPx: 200,
          range: const ClampedRange(0, 60),
        );

        expect(layout.ticks.map((t) => t.value), [0.0, 20.0, 40.0, 60.0]);
      });
    });

    group(
      'given a clamped range with both bounds inside the visible extent',
      () {
        test('when computed, then both end stops are positioned per the '
            'value mapping', () {
          final layout = ribbonLayoutFor(
            value: 30,
            baseSensitivity: 1.0,
            minorTickValue: 20,
            majorTickValue: 40,
            centreY: 100,
            extentPx: 200,
            range: const ClampedRange(0, 60),
          );

          // y(v) = centreY + (value - v) / baseSensitivity.
          expect(layout.endStops, containsAll([130.0, 70.0]));
          expect(layout.endStops, hasLength(2));
        });
      },
    );

    group('given the value is pinned exactly at the maximum', () {
      test('when computed, then the max end stop sits exactly at the '
          'centre (needle) position', () {
        final layout = ribbonLayoutFor(
          value: 60,
          baseSensitivity: 1.0,
          minorTickValue: 20,
          majorTickValue: 40,
          centreY: 100,
          extentPx: 200,
          range: const ClampedRange(0, 60),
        );

        expect(layout.endStops, contains(100.0));
      });
    });

    group('given a bound whose mapped position falls outside the visible '
        'extent', () {
      test('when computed, then it is not included as an end stop', () {
        final layout = ribbonLayoutFor(
          value: 30,
          baseSensitivity: 1.0,
          minorTickValue: 20,
          majorTickValue: 40,
          centreY: 100,
          extentPx: 200,
          range: const ClampedRange(-1000, 60),
        );

        // min maps to y=1130, far outside the 0..200 visible extent.
        expect(layout.endStops, [70.0]);
      });
    });
  });
}

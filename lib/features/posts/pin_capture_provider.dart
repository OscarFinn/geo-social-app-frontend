import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Ephemeral pin-placement state for create-post.
///
/// The pin's live drag position is pixel-space widget state on the map screen —
/// it does not pass through here (that would mean a rebuild every frame). This
/// source holds only the settled facts consumers read:
///   - [active]: a pin interaction is in progress (dragging or placed),
///   - [anchorLat]/[anchorLng]: the GPS spot frozen when the interaction began
///     — the centre of the 50 m placement circle,
///   - [placed]: the pin is down at a valid spot (drives the contextual options),
///   - [lat]/[lng]: the dropped coordinate, computed once at save/create.
/// Lat/lng are plain doubles (not a map-library LatLng) so this stays pure.
class PinCaptureState {
  const PinCaptureState({
    this.active = false,
    this.placed = false,
    this.lat,
    this.lng,
    this.anchorLat,
    this.anchorLng,
  });

  final bool active;
  final bool placed;
  final double? lat;
  final double? lng;
  final double? anchorLat;
  final double? anchorLng;

  PinCaptureState copyWith({bool? placed, double? lat, double? lng}) {
    return PinCaptureState(
      active: active,
      placed: placed ?? this.placed,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      anchorLat: anchorLat,
      anchorLng: anchorLng,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is PinCaptureState &&
      other.active == active &&
      other.placed == placed &&
      other.lat == lat &&
      other.lng == lng &&
      other.anchorLat == anchorLat &&
      other.anchorLng == anchorLng;

  @override
  int get hashCode => Object.hash(active, placed, lat, lng, anchorLat, anchorLng);
}

class PinCaptureNotifier extends Notifier<PinCaptureState> {
  @override
  PinCaptureState build() => const PinCaptureState();

  /// Begins a pin interaction, freezing [anchorLat]/[anchorLng] as the centre of
  /// the 50 m placement circle for its lifetime. Starts un-placed; callers must
  /// `exit()` before a fresh `enter()`.
  void enter({required double anchorLat, required double anchorLng}) {
    state = PinCaptureState(
      active: true,
      anchorLat: anchorLat,
      anchorLng: anchorLng,
    );
  }

  /// Marks the pin down at a valid spot — unlocks the contextual options.
  void place() {
    if (!state.active || state.placed) return;
    state = state.copyWith(placed: true);
  }

  /// Records the dropped coordinate, computed once when the post is saved or
  /// created (never per drag frame).
  void setLatLng(double lat, double lng) {
    if (!state.active) return;
    state = state.copyWith(lat: lat, lng: lng);
  }

  /// The one teardown — clears capture state on every exit (publish, save-draft,
  /// or cancel) so nothing leaks into the next interaction.
  void exit() {
    state = const PinCaptureState();
  }
}

final pinCaptureProvider = NotifierProvider<PinCaptureNotifier, PinCaptureState>(
  PinCaptureNotifier.new,
  name: 'pinCapture',
);

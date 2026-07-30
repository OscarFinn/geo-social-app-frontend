const kClustersSource = 'clusters-source';
const kClustersLayer = 'clusters-layer';
const kGhostClustersSource = 'ghost-clusters-source';
const kGhostClustersLayer = 'ghost-clusters-layer';
const kClusterHullSource = 'cluster-hull-source';
const kClusterHullLayer = 'cluster-hull-layer';
const kClusterHullOutlineLayer = 'cluster-hull-outline-layer';

/// Paints every banded ring feature in [kClusterHullSource]; the inset is in
/// the geometry, so one layer covers all bands.
const kClusterHullRingLayer = 'cluster-hull-ring-layer';
const kClusterHullRingOutlineLayer = 'cluster-hull-ring-line-layer';

/// One layer per band for the hull-less cells' rings — a circle layer holds a
/// single radius, so the bands can't share one the way the hull's do.
String clusterCircleRingLayer(int band) => 'cluster-circle-ring-$band-layer';
const kGhostClusterHullSource = 'ghost-cluster-hull-source';
const kGhostClusterHullLayer = 'ghost-cluster-hull-layer';
const kGhostClusterHullOutlineLayer = 'ghost-cluster-hull-outline-layer';
const kFarSource = 'far-source';
const kFarLayer = 'far-layer';
const kPinSource = 'pin-source';
const kPinLayer = 'pin-layer';
const kPinRadiusSource = 'pin-radius-source';
const kPinRadiusLayer = 'pin-radius-layer';

/// The one source every marker part — the card (photo or text form) and its
/// ground-tie dot — draws through, merged so `symbolZOrder: viewport-y` can
/// depth-sort the two card forms against each other, which two separate
/// layers can never do.
const kMarkerSource = 'marker-source';
const kCardLayer = 'card-layer';

/// The ground-tie dot's layer, filtered to `part: 'dot'` out of
/// [kMarkerSource] — a dot only exists where its marker's card does.
const kMarkerDotLayer = 'marker-dot-layer';
const kConnectorSource = 'connector-source';
const kConnectorLayer = 'connector-layer';

/// The connector's pointer, on a layer of its own so it can carry the card's
/// float as an unscaled screen-space translate the way the card layers do.
const kConnectorPointerLayer = 'connector-pointer-layer';

/// The debug capture's frozen view quad, drawn on the map plane. Empty
/// except while a capture is held.
const kCaptureQuadSource = 'capture-quad-source';
const kCaptureQuadLayer = 'capture-quad-layer';
const kCaptureQuadOutlineLayer = 'capture-quad-outline-layer';

/// The debug view quad's equidistant bands, for reading where the eyeline
/// falls at a given pitch. Empty except while toggled on.
const kViewQuadBandSource = 'view-quad-band-source';
const kViewQuadBandLayer = 'view-quad-band-layer';

/// The debug candidacy quad — the view quad after near-edge padding —
/// outlined on the map plane. Empty except while the bands are toggled on.
const kCandidacyQuadSource = 'candidacy-quad-source';
const kCandidacyQuadOutlineLayer = 'candidacy-quad-outline-layer';

// Registered `addImage` names for the marker-frame images
// (`ui/marker/marker_frame_images.dart` composes the bytes; feature
// builders/layers here just need the names to reference).
const kMarkerFramePhotoImage = 'marker-frame-photo';
const kMarkerFrameTextImage = 'marker-frame-text';
const kMarkerFramePhotoSkeletonImage = 'marker-frame-photo-skeleton';
const kMarkerFrameTextSkeletonImage = 'marker-frame-text-skeleton';

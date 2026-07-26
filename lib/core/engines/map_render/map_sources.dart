const kClustersSource = 'clusters-source';
const kClustersLayer = 'clusters-layer';
const kGhostClustersSource = 'ghost-clusters-source';
const kGhostClustersLayer = 'ghost-clusters-layer';
const kClusterHullSource = 'cluster-hull-source';
const kClusterHullLayer = 'cluster-hull-layer';
const kClusterHullOutlineLayer = 'cluster-hull-outline-layer';
const kGhostClusterHullSource = 'ghost-cluster-hull-source';
const kGhostClusterHullLayer = 'ghost-cluster-hull-layer';
const kGhostClusterHullOutlineLayer = 'ghost-cluster-hull-outline-layer';
const kFarSource = 'far-source';
const kFarLayer = 'far-layer';
const kPinSource = 'pin-source';
const kPinLayer = 'pin-layer';
const kPinRadiusSource = 'pin-radius-source';
const kPinRadiusLayer = 'pin-radius-layer';
const kDotSource = 'dot-source';
const kDotLayer = 'dot-layer';
const kStemSource = 'stem-source';
const kStemLayer = 'stem-layer';
const kPreviewSource = 'preview-source';
const kPreviewLayer = 'preview-layer';
const kTextMarkerSource = 'text-marker-source';
const kTextMarkerLayer = 'text-marker-layer';
const kConnectorSource = 'connector-source';
const kConnectorLayer = 'connector-layer';

/// The connector's pointer, on a layer of its own so it can carry the card's
/// float as an unscaled screen-space translate the way the card layers do.
const kConnectorPointerLayer = 'connector-pointer-layer';

// Registered `addImage` names for the marker-frame images (`ui/marker_frame_images.dart`
// composes the bytes; feature builders/layers here just need the names to
// reference).
const kMarkerFramePhotoImage = 'marker-frame-photo';
const kMarkerFrameTextImage = 'marker-frame-text';
const kMarkerFramePhotoSkeletonImage = 'marker-frame-photo-skeleton';
const kMarkerFrameTextSkeletonImage = 'marker-frame-text-skeleton';

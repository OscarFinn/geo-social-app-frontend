/// Enable via `--dart-define=MAP_DEBUG=true`. Dead-code eliminated when off.
///
/// Gates the map's whole debug instrument: the readout HUD, the capture
/// freeze and its frozen view-quad layers, and the off-screen classification
/// that feeds both. Const so a normal build compiles the lot out rather than
/// merely hiding it — the classification walks every rendered cell, which is
/// not a cost a shipped run should pay to render nothing.
///
/// `cameraSettledProvider`'s quad itself stays outside this flag: the quad is
/// production machinery the marker and cell culls are moving onto, and
/// writing it costs one assignment per settle.
///
/// Deliberately import-free. The scene provider reads this flag and the debug
/// readout reads the scene provider, so anything else living here would put
/// the two in an import cycle — the readout is in `map_debug_readout.dart`.
library;

const kMapDebug = bool.fromEnvironment('MAP_DEBUG');

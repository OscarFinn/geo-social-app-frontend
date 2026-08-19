/// The compose surface's own marker preview -- ground dot, connector, card
/// -- shown at the pin's fixed screen position while `CreatePostEntry` is on
/// top of the panel stack. A sibling of `MarkerOverlay` in the map screen's
/// stack, mounted outside its content-opacity fade: unlike a real marker
/// this one is never faded, projected, or plumbed into `MarkerOverlayModel`.
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import 'package:geo_social/core/engines/map_render/scene_marker.dart'
    show PhotoMarker, TextMarker;

import 'marker_card.dart';
import 'marker_connector_path.dart';
import '../map_layer_style.dart';
import '../marker/marker_style.dart';

/// Clearance the compose framing adds on top of the photo card's own height
/// and float, so the connector and the card's top edge never sit flush
/// against the inset band's own edge. Tunable.
const double kComposeMarkerHeadroomMarginPx = 12.0;

/// Extra top content inset the compose surface reserves above the ordinary
/// safe-area padding, so the whole marker -- ground dot, connector and card
/// -- stays inside the visible band. Sized for the photo form (the taller of
/// the two) always, so attaching or removing a photo never reframes the
/// camera.
final double kComposeMarkerHeadroomPx =
    kMarkerStyle.photoSize.height +
    kMarkerStyle.cardFloatPx +
    kComposeMarkerHeadroomMarginPx;

/// The id the preview's own card content is keyed under -- there is only
/// ever one, so any constant string would do; named for what it renders.
const _kPreviewId = 'compose-preview';

class ComposeMarkerPreview extends StatefulWidget {
  const ComposeMarkerPreview({
    super.key,
    required this.insets,
    required this.settled,
    required this.body,
    required this.hasPhoto,
    this.photoFile,
    this.photoProvider,
  });

  /// The map content insets currently applied to the engine. The ground
  /// point is the centre of the inset-reduced viewport -- exactly where the
  /// locked, settled camera is centred -- so no projection is needed.
  final EdgeInsets insets;

  /// Gates the whole preview: hidden while the camera is still easing toward
  /// the framing [insets] describes, including the adjust-pin round trip.
  final bool settled;

  /// Live caption text. Whitespace-only reads as no caption, same as a
  /// published post whose body hasn't resolved yet.
  final ValueListenable<String> body;

  /// Selects the card's form -- mirrors the compose form's own hasPhoto
  /// switch, so the two surfaces never disagree about which form is showing.
  final bool hasPhoto;

  /// A freshly captured local photo, decoded here at a size near the card's
  /// own device pixels rather than its full capture resolution. Null on
  /// edit-draft or no photo.
  final XFile? photoFile;

  /// An edit-draft's existing image, resolved to a bitmap here. Null on
  /// fresh compose or no photo.
  final ImageProvider? photoProvider;

  @override
  State<ComposeMarkerPreview> createState() => _ComposeMarkerPreviewState();
}

class _ComposeMarkerPreviewState extends State<ComposeMarkerPreview> {
  ui.Image? _photoImage;
  int _decodeGeneration = 0;
  bool _photoLoadStarted = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Kicks off the first decode once, here rather than initState -- the
    // photo source needs MediaQuery/the ambient image configuration, neither
    // reliably available before a widget's first dependency resolution.
    if (!_photoLoadStarted) {
      _photoLoadStarted = true;
      _reloadPhoto();
    }
  }

  @override
  void didUpdateWidget(covariant ComposeMarkerPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.photoFile, widget.photoFile) ||
        !identical(oldWidget.photoProvider, widget.photoProvider)) {
      _reloadPhoto();
    }
  }

  /// Starts a fresh decode for whichever photo source is current, dropping
  /// back to the skeleton immediately -- a stale bitmap under a new photo's
  /// identity reads as a bug, not a smooth transition. [_decodeGeneration]
  /// lets a superseded decode's own completion drop silently instead of
  /// racing a later one to paint.
  void _reloadPhoto() {
    final generation = ++_decodeGeneration;
    _setPhotoImage(null);
    final file = widget.photoFile;
    final provider = widget.photoProvider;
    if (file == null && provider == null) return;

    final decode = file != null
        ? _decodeLocalPhoto(file, MediaQuery.devicePixelRatioOf(context))
        : _decodeProviderImage(
            provider!,
            createLocalImageConfiguration(context),
          );
    decode.then(
      (image) {
        if (!mounted || generation != _decodeGeneration) {
          image.dispose();
          return;
        }
        _setPhotoImage(image);
      },
      onError: (Object _, StackTrace _) {
        // Leaves the skeleton showing -- a decode failure here is no worse
        // than the photo never having landed.
      },
    );
  }

  void _setPhotoImage(ui.Image? image) {
    _photoImage?.dispose();
    setState(() => _photoImage = image);
  }

  @override
  void dispose() {
    _photoImage?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.settled) return const SizedBox.shrink();

    final screen = MediaQuery.sizeOf(context);
    final insets = widget.insets;
    final ground = Offset(
      insets.left + (screen.width - insets.left - insets.right) / 2,
      insets.top + (screen.height - insets.top - insets.bottom) / 2,
    );
    final form = widget.hasPhoto ? const PhotoMarker() : const TextMarker();
    final cardSize = cardFrameSizeFor(form);
    // Straight vertical run: the card sits centred directly above the ground
    // dot, its bottom edge floated by exactly cardFloatPx -- the same
    // attachment a real marker's connector draws to.
    final cardScreen = Offset(ground.dx, ground.dy - kMarkerStyle.cardFloatPx);
    final route = connectorRouteFor(form, cardScreen, ground);

    return IgnorePointer(
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _ConnectorPainter(route: route, groundPoint: ground),
            ),
          ),
          Positioned(
            left: cardScreen.dx - cardSize.width / 2,
            top: cardScreen.dy - cardSize.height,
            child: SizedBox(
              width: cardSize.width,
              height: cardSize.height,
              child: ValueListenableBuilder<String>(
                valueListenable: widget.body,
                builder: (context, body, _) => MarkerCard(
                  id: _kPreviewId,
                  form: form,
                  photoImages: _photoImage == null
                      ? const {}
                      : {_kPreviewId: _photoImage!},
                  cardBodies: body.trim().isEmpty
                      ? const {}
                      : {_kPreviewId: body},
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Paints [route]'s connector -- elbow outline plus card-end pointer -- then
/// the ground dot, reusing exactly the paths and colours the real overlay
/// draws (`marker_overlay.dart`'s `MarkerGroundPainter`) for this one static
/// marker instead of a whole model.
class _ConnectorPainter extends CustomPainter {
  const _ConnectorPainter({required this.route, required this.groundPoint});

  final ConnectorRoute? route;
  final Offset groundPoint;

  @override
  void paint(Canvas canvas, Size size) {
    final route = this.route;
    if (route != null) {
      canvas.drawPath(
        elbowPathFor(route),
        Paint()
          ..color = kMarkerStyle.connectorColor
          ..strokeWidth = kMarkerStyle.connectorStrokeWidthPx
          ..style = PaintingStyle.stroke,
      );
      canvas.drawPath(
        pointerPathFor(route),
        Paint()..color = kMarkerStyle.connectorColor,
      );
    }
    canvas.drawCircle(
      groundPoint,
      kMapLayerStyle.groundDotRadiusPx,
      Paint()..color = kMapLayerStyle.groundDotColor,
    );
  }

  @override
  bool shouldRepaint(covariant _ConnectorPainter oldDelegate) =>
      oldDelegate.route != route || oldDelegate.groundPoint != groundPoint;
}

/// Decodes [file]'s bytes to a bitmap sized near the card's own device
/// pixels, not the camera's full capture resolution -- the card has no use
/// for a multi-megapixel decode.
Future<ui.Image> _decodeLocalPhoto(XFile file, double devicePixelRatio) async {
  final bytes = await file.readAsBytes();
  final codec = await ui.instantiateImageCodec(
    bytes,
    targetWidth: (kMarkerStyle.photoSize.width * devicePixelRatio).round(),
  );
  final frame = await codec.getNextFrame();
  return frame.image;
}

/// Resolves [provider] to its decoded bitmap through the ordinary
/// [ImageStream] pipeline -- the same route every other image widget takes.
/// Clones the frame's image: the stream's own copy is only guaranteed to
/// outlive its listener, and this caller keeps its handle well past that.
Future<ui.Image> _decodeProviderImage(
  ImageProvider provider,
  ImageConfiguration configuration,
) {
  final completer = Completer<ui.Image>();
  late ImageStreamListener listener;
  final stream = provider.resolve(configuration);
  listener = ImageStreamListener(
    (info, _) {
      stream.removeListener(listener);
      completer.complete(info.image.clone());
    },
    onError: (error, stackTrace) {
      stream.removeListener(listener);
      completer.completeError(error, stackTrace);
    },
  );
  stream.addListener(listener);
  return completer.future;
}

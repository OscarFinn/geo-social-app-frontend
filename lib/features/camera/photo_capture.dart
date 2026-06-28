import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import 'camera_capture_screen.dart';

/// Contract for launching the camera and returning a captured file, or null if
/// the user cancelled. The real implementation pushes [CameraCaptureScreen];
/// tests inject a fake via [capturePhotoProvider].
typedef CapturePhotoFn = Future<XFile?> Function(BuildContext context);

final capturePhotoProvider = Provider<CapturePhotoFn>(
  (_) => openCameraScreen,
  name: 'capturePhoto',
);

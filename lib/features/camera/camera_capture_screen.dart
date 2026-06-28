import 'package:camerawesome/camerawesome_plugin.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

/// Opens the full-screen camera and returns the captured [XFile], or null if
/// the user cancelled without taking a photo.
Future<XFile?> openCameraScreen(BuildContext context) {
  return Navigator.of(context).push<XFile>(
    MaterialPageRoute(builder: (_) => const _CameraCaptureScreen()),
  );
}

class _CameraCaptureScreen extends StatelessWidget {
  const _CameraCaptureScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: CameraAwesomeBuilder.awesome(
        saveConfig: SaveConfig.photo(),
        onMediaCaptureEvent: (event) {
          if (event.status == MediaCaptureStatus.success && event.isPicture) {
            event.captureRequest.when(
              single: (single) {
                final file = single.file;
                if (file != null && context.mounted) {
                  Navigator.of(context).pop(XFile(file.path));
                }
              },
            );
          }
        },
      ),
    );
  }
}

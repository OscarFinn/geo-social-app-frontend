import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:geo_social/core/network/client.dart';

/// Requests a presigned R2 upload URL from the backend.
///
/// Returns the `upload_url` to PUT bytes to and the `public_url` that becomes
/// the post's `image_url` once the upload completes.
Future<({String uploadUrl, String publicUrl})> requestUploadUrl({
  required String kind,
  required String contentType,
  required int contentLength,
}) async {
  final response = await dio.post('/media/upload-url', data: {
    'kind': kind,
    'content_type': contentType,
    'content_length': contentLength,
  });
  final json = response.data as Map<String, dynamic>;
  return (
    uploadUrl: json['upload_url'] as String,
    publicUrl: json['public_url'] as String,
  );
}

/// PUTs [bytes] to a presigned R2 [uploadUrl].
Future<void> putBytes(
    String uploadUrl, Uint8List bytes, String contentType) async {
  final client = Dio();
  await client.put(
    uploadUrl,
    data: Stream.fromIterable([bytes]),
    options: Options(
      headers: {
        'Content-Type': contentType,
        'Content-Length': bytes.length,
      },
      // Presigned URL doesn't use the app's auth headers.
      extra: {'skipAuth': true},
    ),
  );
}

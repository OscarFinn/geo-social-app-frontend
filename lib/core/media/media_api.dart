import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:geo_social/core/models/signed_media.dart';
import 'package:geo_social/core/network/client.dart';

/// Requests a presigned R2 upload URL from the backend.
///
/// Returns the `upload_url` to PUT bytes to and the object `key` to persist
/// on the post/avatar (as `image_key`/`avatar_key`) once the upload
/// completes. Reading the upload back afterwards goes through [SignedMedia],
/// not this key directly — the bucket is private.
Future<({String uploadUrl, String key})> requestUploadUrl({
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
    key: json['key'] as String,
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

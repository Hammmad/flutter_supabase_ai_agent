import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'api_client.dart';
import 'app_exception.dart';
import 'models/document.dart';

class DocumentRepository {
  DocumentRepository(this._api, this._storage);

  final ApiClient _api;

  /// Used for one thing only: sending file bytes to a signed upload URL the
  /// API handed out. It never decides what the user may upload.
  final SupabaseStorageClient _storage;

  /// `GET /v1/workspaces/{id}/documents`, newest first.
  Future<List<Document>> fetchAll(String workspaceId) => guard(() async {
    final json = await _api.get('/workspaces/$workspaceId/documents');
    return (json!['items'] as List<dynamic>)
        .map((item) => Document.fromJson(item as Map<String, dynamic>))
        .toList();
  });

  /// The three-step upload. File bytes never pass through our API.
  Future<Document> upload({
    required String workspaceId,
    required String fileName,
    required Uint8List bytes,
  }) => guard(() async {
    final extension = fileName.split('.').last.toLowerCase();
    final mimeType = Document.mimeTypes[extension];
    if (mimeType == null) {
      throw const AppException('Only .txt and .md files are supported.');
    }
    if (bytes.length > Document.maxBytes) {
      throw const AppException('Files can be at most 1 MB.');
    }

    // 1. Register: the API checks membership and limits, creates a
    //    'pending' row and returns a single-use upload token.
    final registered = await _api.post('/workspaces/$workspaceId/documents', {
      'title': fileName,
      'mimeType': mimeType,
      'sizeBytes': bytes.length,
    });
    final document = Document.fromJson(
      registered!['document'] as Map<String, dynamic>,
    );
    final upload = registered['upload'] as Map<String, dynamic>;

    // 2. Upload the bytes straight to Storage with that token.
    await _storage
        .from('documents')
        .uploadBinaryToSignedUrl(
          upload['path'] as String,
          upload['token'] as String,
          bytes,
          FileOptions(contentType: mimeType),
        );

    // 3. Ask the API to confirm the file arrived: 'pending' → 'uploaded'.
    final completed = await _api.post('/documents/${document.id}/complete', {});
    return Document.fromJson(completed!);
  });

  /// `DELETE /v1/documents/{id}`: the row and the file.
  Future<void> delete(String id) => guard(() => _api.delete('/documents/$id'));
}

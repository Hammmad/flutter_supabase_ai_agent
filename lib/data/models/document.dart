/// Where a document is in its life: registered, file confirmed, then (M3c)
/// split into chunks for the AI.
enum DocumentStatus {
  pending,
  uploaded,
  processing,
  ready,
  failed;

  /// Unknown values from a newer API show as [pending] instead of crashing.
  static DocumentStatus fromJson(Object? value) =>
      values.asNameMap()[value] ?? DocumentStatus.pending;
}

/// `Document` in the API contract.
class Document {
  const Document({
    required this.id,
    required this.workspaceId,
    required this.title,
    required this.mimeType,
    required this.sizeBytes,
    required this.status,
    required this.createdAt,
  });

  factory Document.fromJson(Map<String, dynamic> json) => Document(
    id: json['id'] as String,
    workspaceId: json['workspaceId'] as String,
    title: json['title'] as String,
    mimeType: json['mimeType'] as String,
    sizeBytes: json['sizeBytes'] as int,
    status: DocumentStatus.fromJson(json['status']),
    createdAt: DateTime.parse(json['createdAt'] as String),
  );

  /// Must match the API, the table and the bucket: 1 MB.
  static const maxBytes = 1048576;

  /// The file types the API accepts, by extension.
  static const mimeTypes = {'txt': 'text/plain', 'md': 'text/markdown'};

  final String id;
  final String workspaceId;
  final String title;
  final String mimeType;
  final int sizeBytes;
  final DocumentStatus status;
  final DateTime createdAt;
}

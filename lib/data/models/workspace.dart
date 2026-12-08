/// A row of `public.workspaces`.
class Workspace {
  const Workspace({
    required this.id,
    required this.name,
    required this.ownerId,
    required this.createdAt,
  });

  factory Workspace.fromJson(Map<String, dynamic> json) => Workspace(
    id: json['id'] as String,
    name: json['name'] as String,
    ownerId: json['owner_id'] as String,
    createdAt: DateTime.parse(json['created_at'] as String),
  );

  /// Must match the check on `workspaces.name` in 02_workspaces.sql.
  static const nameMaxLength = 80;

  final String id;
  final String name;
  final String ownerId;
  final DateTime createdAt;

  bool isOwnedBy(String? userId) => ownerId == userId;
}

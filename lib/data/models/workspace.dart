/// The caller's role in a workspace.
enum WorkspaceRole {
  owner,
  member;

  /// Unknown values fall back to [member], the role with the fewest rights.
  /// If a later API version adds a role (say "viewer"), this app version
  /// keeps working instead of crashing on it.
  static WorkspaceRole fromJson(Object? value) =>
      values.asNameMap()[value] ?? WorkspaceRole.member;
}

/// `Workspace` in the API contract.
class Workspace {
  const Workspace({
    required this.id,
    required this.name,
    required this.ownerId,
    required this.role,
    required this.createdAt,
  });

  factory Workspace.fromJson(Map<String, dynamic> json) => Workspace(
    id: json['id'] as String,
    name: json['name'] as String,
    ownerId: json['ownerId'] as String,
    role: WorkspaceRole.fromJson(json['role']),
    createdAt: DateTime.parse(json['createdAt'] as String),
  );

  /// Must match the API's rule for workspace names.
  static const nameMaxLength = 80;

  final String id;
  final String name;
  final String ownerId;
  final WorkspaceRole role;
  final DateTime createdAt;

  bool get isOwner => role == WorkspaceRole.owner;
}

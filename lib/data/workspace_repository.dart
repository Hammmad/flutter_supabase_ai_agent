import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_exception.dart';
import 'models/workspace.dart';

class WorkspaceRepository {
  WorkspaceRepository(this._client);

  final SupabaseClient _client;

  static const _columns = 'id, name, owner_id, created_at';

  /// Workspaces the user can see. There is no user filter here on purpose:
  /// the select policy returns only workspaces the user owns or belongs to.
  Future<List<Workspace>> fetchMine() => guard(() async {
    final rows = await _client
        .from('workspaces')
        .select(_columns)
        .order('created_at');
    return rows.map(Workspace.fromJson).toList();
  });

  /// Creates a workspace owned by the signed-in user.
  ///
  /// Only `name` is sent: `owner_id` comes from its default, `auth.uid()`,
  /// and the trigger adds the owner membership row.
  Future<Workspace> create(String name) => guard(() async {
    final row = await _client
        .from('workspaces')
        .insert({'name': name.trim()})
        .select(_columns)
        .single();
    return Workspace.fromJson(row);
  });
}

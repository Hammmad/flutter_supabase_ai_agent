import 'api_client.dart';
import 'app_exception.dart';
import 'models/workspace.dart';

class WorkspaceRepository {
  WorkspaceRepository(this._api);

  final ApiClient _api;

  /// Workspaces the user belongs to: `GET /v1/workspaces`.
  Future<List<Workspace>> fetchMine() => guard(() async {
    final json = await _api.get('/workspaces');
    final items = json!['items'] as List<dynamic>;
    return items
        .map((item) => Workspace.fromJson(item as Map<String, dynamic>))
        .toList();
  });

  /// Creates a workspace owned by the signed-in user: `POST /v1/workspaces`.
  Future<Workspace> create(String name) => guard(() async {
    final json = await _api.post('/workspaces', {'name': name.trim()});
    return Workspace.fromJson(json!);
  });
}

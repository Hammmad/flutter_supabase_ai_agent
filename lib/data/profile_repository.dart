import 'api_client.dart';
import 'app_exception.dart';
import 'models/profile.dart';

class ProfileRepository {
  ProfileRepository(this._api);

  final ApiClient _api;

  /// The signed-in user's profile: `GET /v1/me`.
  Future<Profile> fetchMine() => guard(() async {
    final json = await _api.get('/me');
    return Profile.fromJson(json!);
  });
}

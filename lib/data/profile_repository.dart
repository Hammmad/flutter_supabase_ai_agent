import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_exception.dart';
import 'models/profile.dart';

class ProfileRepository {
  ProfileRepository(this._client);

  final SupabaseClient _client;

  /// The signed-in user's profile.
  ///
  /// RLS already limits `profiles` to the user's own row. The `eq` filter
  /// states the intent and lets Postgres use the primary key.
  Future<Profile> fetchMine() => guard(() async {
    final row = await _client
        .from('profiles')
        .select('id, display_name')
        .eq('id', _client.auth.currentUser!.id)
        .single();
    return Profile.fromJson(row);
  });
}

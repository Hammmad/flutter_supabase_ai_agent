/// `GET /v1/me` in the API contract.
class Profile {
  const Profile({required this.id, required this.displayName, this.email});

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
    id: json['id'] as String,
    displayName: json['displayName'] as String,
    email: json['email'] as String?,
  );

  final String id;
  final String displayName;
  final String? email;
}

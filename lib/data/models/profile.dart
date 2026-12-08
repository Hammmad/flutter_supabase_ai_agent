/// A row of `public.profiles`.
class Profile {
  const Profile({required this.id, required this.displayName});

  factory Profile.fromJson(Map<String, dynamic> json) => Profile(
    id: json['id'] as String,
    displayName: json['display_name'] as String,
  );

  final String id;
  final String displayName;
}

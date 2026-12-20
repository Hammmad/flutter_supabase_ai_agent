import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'config/supabase_config.dart';
import 'custom_views/custom_views.dart';
import 'data/api_client.dart';
import 'data/document_repository.dart';
import 'data/profile_repository.dart';
import 'data/workspace_repository.dart';
import 'pages/design_system_page.dart';
import 'pages/home_page.dart';
import 'pages/login_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  if (SupabaseConfig.isConfigured) {
    await Supabase.initialize(
      url: SupabaseConfig.url,
      publishableKey: SupabaseConfig.publishableKey,
    );
  }

  runApp(const MyApp());
}

/// Shortcut to the Supabase client. Only valid after [Supabase.initialize].
SupabaseClient get supabase => Supabase.instance.client;

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    final app = MaterialApp(
      title: 'AI Workspace',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      home: SupabaseConfig.isConfigured
          ? const AuthGate()
          : const MissingConfigPage(),
    );
    if (!SupabaseConfig.isConfigured) return app;

    // Created once for the whole app; cubits get them with context.read().
    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider(create: (_) => ApiClient(supabase.auth)),
        RepositoryProvider(
          create: (context) => ProfileRepository(context.read<ApiClient>()),
        ),
        RepositoryProvider(
          create: (context) => WorkspaceRepository(context.read<ApiClient>()),
        ),
        RepositoryProvider(
          create: (context) =>
              DocumentRepository(context.read<ApiClient>(), supabase.storage),
        ),
      ],
      child: app,
    );
  }
}

/// Shows the login page or the home page depending on the auth session,
/// and reacts to sign-in / sign-out events.
class AuthGate extends StatelessWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<AuthState>(
      stream: supabase.auth.onAuthStateChange,
      builder: (context, snapshot) {
        final session = snapshot.data?.session ?? supabase.auth.currentSession;
        return session == null ? const LoginPage() : const HomePage();
      },
    );
  }
}

class MissingConfigPage extends StatelessWidget {
  const MissingConfigPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: AppEmptyState(
        icon: Icons.key_outlined,
        title: 'Supabase is not configured',
        message:
            'Fill in env.json with your project URL and publishable key, then run:\n'
            'flutter run --dart-define-from-file=env.json',
        actionLabel: 'View components',
        onAction: () => DesignSystemPage.open(context),
      ),
    );
  }
}

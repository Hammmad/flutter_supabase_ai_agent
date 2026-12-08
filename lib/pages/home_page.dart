import 'package:flutter/material.dart';

import '../custom_views/custom_views.dart';
import '../data/app_exception.dart';
import '../data/models/profile.dart';
import '../data/models/workspace.dart';
import '../data/profile_repository.dart';
import '../data/workspace_repository.dart';
import '../main.dart';
import 'create_workspace_dialog.dart';
import 'design_system_page.dart';
import 'workspace_page.dart';

/// Signed-in home: greets the user and lists their workspaces.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _profiles = ProfileRepository(supabase);
  final _workspaces = WorkspaceRepository(supabase);

  Profile? _profile;
  List<Workspace>? _items;
  AppException? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final (profile, items) = await (
        _profiles.fetchMine(),
        _workspaces.fetchMine(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _profile = profile;
        _items = items;
      });
    } on ParallelWaitError<(Profile?, List<Workspace>?), dynamic> catch (e) {
      if (!mounted) return;
      final (profileError, itemsError) = e.errors;
      setState(() {
        _error = AppException.from(
          (profileError ?? itemsError as Object).error,
        );
      });
    }
  }

  Future<void> _create() async {
    final created = await CreateWorkspaceDialog.show(context, _workspaces);
    if (created == null || !mounted) return;
    setState(() => _items = [...?_items, created]);
    AppSnackbar.success(context, 'Created "${created.name}".');
  }

  void _open(Workspace workspace) => Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => WorkspacePage(workspace: workspace)),
  );

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppAppBar(
        title: 'AI Workspace',
        subtitle: supabase.auth.currentUser?.email,
        actions: [
          AppIconButton(
            icon: Icons.palette_outlined,
            tooltip: 'Components',
            onPressed: () => DesignSystemPage.open(context),
          ),
          AppIconButton(
            icon: Icons.logout,
            tooltip: 'Sign out',
            onPressed: () => supabase.auth.signOut(),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_error != null) {
      return AppEmptyState.error(message: _error!.message, onAction: _load);
    }
    final items = _items;
    if (items == null) return const AppLoader();
    if (items.isEmpty) {
      return AppEmptyState(
        icon: Icons.workspaces_outline,
        title: 'Hi, ${_profile!.displayName}',
        message: 'Create your first workspace to get started.',
        actionLabel: 'New workspace',
        onAction: _create,
      );
    }

    final userId = supabase.auth.currentUser?.id;
    return RefreshIndicator(
      onRefresh: _load,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: ListView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            children: [
              Text('Hi, ${_profile!.displayName}', style: AppTextStyles.title),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                'Your workspaces',
                style: AppTextStyles.body.copyWith(
                  color: AppColors.textSecondary,
                ),
              ),
              AppSpacing.gapLg,
              for (final workspace in items) ...[
                _WorkspaceTile(
                  workspace: workspace,
                  isOwner: workspace.isOwnedBy(userId),
                  onTap: () => _open(workspace),
                ),
                AppSpacing.gapSm,
              ],
              AppSpacing.gapSm,
              AppButton.secondary(
                label: 'New workspace',
                icon: Icons.add,
                onPressed: _create,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WorkspaceTile extends StatelessWidget {
  const _WorkspaceTile({
    required this.workspace,
    required this.isOwner,
    required this.onTap,
  });

  final Workspace workspace;
  final bool isOwner;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      onTap: onTap,
      child: Row(
        children: [
          const Icon(Icons.workspaces_outline, color: AppColors.primary),
          AppSpacing.gapMd,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(workspace.name, style: AppTextStyles.bodyMedium),
                Text(
                  isOwner ? 'Owner' : 'Member',
                  style: AppTextStyles.caption,
                ),
              ],
            ),
          ),
          const Icon(Icons.chevron_right, color: AppColors.textMuted),
        ],
      ),
    );
  }
}

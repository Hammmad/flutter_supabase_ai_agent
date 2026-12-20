import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../blocs/workspaces_cubit.dart';
import '../custom_views/custom_views.dart';
import '../data/models/workspace.dart';
import '../main.dart';
import 'create_workspace_dialog.dart';
import 'design_system_page.dart';
import 'workspace_page.dart';

/// Signed-in home: greets the user and lists their workspaces.
class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) =>
          WorkspacesCubit(context.read(), context.read())..load(),
      child: const _HomeView(),
    );
  }
}

class _HomeView extends StatelessWidget {
  const _HomeView();

  Future<void> _create(BuildContext context) async {
    final cubit = context.read<WorkspacesCubit>();
    final created = await CreateWorkspaceDialog.show(context, cubit.create);
    if (created != null && context.mounted) {
      AppSnackbar.success(context, 'Created "${created.name}".');
    }
  }

  void _open(BuildContext context, Workspace workspace) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => WorkspacePage(workspace: workspace),
        ),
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
      body: BlocBuilder<WorkspacesCubit, WorkspacesState>(
        builder: (context, state) => switch (state) {
          WorkspacesLoading() => const AppLoader(),
          WorkspacesFailure(:final message) => AppEmptyState.error(
            message: message,
            onAction: () => context.read<WorkspacesCubit>().load(),
          ),
          WorkspacesLoaded(:final profile, :final items) when items.isEmpty =>
            AppEmptyState(
              icon: Icons.workspaces_outline,
              title: 'Hi, ${profile.displayName}',
              message: 'Create your first workspace to get started.',
              actionLabel: 'New workspace',
              onAction: () => _create(context),
            ),
          WorkspacesLoaded(:final profile, :final items) => RefreshIndicator(
            onRefresh: () => context.read<WorkspacesCubit>().load(),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    Text(
                      'Hi, ${profile.displayName}',
                      style: AppTextStyles.title,
                    ),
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
                        onTap: () => _open(context, workspace),
                      ),
                      AppSpacing.gapSm,
                    ],
                    AppSpacing.gapSm,
                    AppButton.secondary(
                      label: 'New workspace',
                      icon: Icons.add,
                      onPressed: () => _create(context),
                    ),
                  ],
                ),
              ),
            ),
          ),
        },
      ),
    );
  }
}

class _WorkspaceTile extends StatelessWidget {
  const _WorkspaceTile({required this.workspace, required this.onTap});

  final Workspace workspace;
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
                  workspace.isOwner ? 'Owner' : 'Member',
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

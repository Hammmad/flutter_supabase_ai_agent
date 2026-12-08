import 'package:flutter/material.dart';

import '../custom_views/custom_views.dart';
import '../data/models/workspace.dart';
import '../main.dart';

/// Inside one workspace. Documents, Chat and Tasks arrive in Milestone 3.
class WorkspacePage extends StatelessWidget {
  const WorkspacePage({super.key, required this.workspace});

  final Workspace workspace;

  @override
  Widget build(BuildContext context) {
    final isOwner = workspace.isOwnedBy(supabase.auth.currentUser?.id);
    return Scaffold(
      appBar: AppAppBar(
        title: workspace.name,
        subtitle: isOwner ? 'Owner' : 'Member',
      ),
      body: const AppEmptyState(
        icon: Icons.construction_outlined,
        title: 'Documents, chat and tasks',
        message: 'These arrive in Milestone 3.',
      ),
    );
  }
}

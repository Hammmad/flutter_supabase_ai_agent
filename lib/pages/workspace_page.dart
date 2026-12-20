import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../blocs/documents_cubit.dart';
import '../custom_views/custom_views.dart';
import '../data/app_exception.dart';
import '../data/models/document.dart';
import '../data/models/workspace.dart';

/// Inside one workspace: its documents. Chat and Tasks arrive in M3d.
class WorkspacePage extends StatelessWidget {
  const WorkspacePage({super.key, required this.workspace});

  final Workspace workspace;

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (context) => DocumentsCubit(context.read(), workspace.id)..load(),
      child: _WorkspaceView(workspace),
    );
  }
}

class _WorkspaceView extends StatelessWidget {
  const _WorkspaceView(this.workspace);

  final Workspace workspace;

  Future<void> _upload(BuildContext context) async {
    final cubit = context.read<DocumentsCubit>();
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: Document.mimeTypes.keys.toList(),
    );
    if (file == null) return; // cancelled

    try {
      // Files are at most 1 MB, so reading them whole is fine (web and Android).
      final document = await cubit.upload(file.name, await file.readAsBytes());
      if (context.mounted) {
        AppSnackbar.success(context, 'Uploaded "${document.title}".');
      }
    } on AppException catch (e) {
      if (context.mounted) AppSnackbar.error(context, e.message);
    }
  }

  Future<void> _delete(BuildContext context, Document document) async {
    final cubit = context.read<DocumentsCubit>();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete document?'),
        content: Text(
          '"${document.title}" will be removed for everyone in this workspace.',
        ),
        actions: [
          AppButton.text(
            label: 'Cancel',
            onPressed: () => Navigator.pop(context, false),
          ),
          AppButton.danger(
            label: 'Delete',
            expand: false,
            onPressed: () => Navigator.pop(context, true),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await cubit.delete(document);
      if (context.mounted) AppSnackbar.success(context, 'Deleted.');
    } on AppException catch (e) {
      if (context.mounted) AppSnackbar.error(context, e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppAppBar(
        title: workspace.name,
        subtitle: workspace.isOwner ? 'Owner' : 'Member',
      ),
      body: BlocBuilder<DocumentsCubit, DocumentsState>(
        builder: (context, state) => switch (state) {
          DocumentsLoading() => const AppLoader(),
          DocumentsFailure(:final message) => AppEmptyState.error(
            message: message,
            onAction: () => context.read<DocumentsCubit>().load(),
          ),
          DocumentsLoaded(:final items, :final uploading) when items.isEmpty =>
            AppEmptyState(
              icon: Icons.description_outlined,
              title: 'No documents yet',
              message: 'Upload .txt or .md notes (up to 1 MB) for the AI to read.',
              actionLabel: uploading ? 'Uploading…' : 'Upload a file',
              onAction: uploading ? null : () => _upload(context),
            ),
          DocumentsLoaded(:final items, :final uploading) => RefreshIndicator(
            onRefresh: () => context.read<DocumentsCubit>().load(),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: ListView(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  children: [
                    Text('Documents', style: AppTextStyles.title),
                    AppSpacing.gapLg,
                    for (final document in items) ...[
                      _DocumentTile(
                        document: document,
                        onDelete: () => _delete(context, document),
                      ),
                      AppSpacing.gapSm,
                    ],
                    AppSpacing.gapSm,
                    AppButton.secondary(
                      label: 'Upload a file',
                      icon: Icons.upload_file,
                      isLoading: uploading,
                      onPressed: uploading ? null : () {
                        print('CLICKED');
                        _upload(context);
                      },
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

class _DocumentTile extends StatelessWidget {
  const _DocumentTile({required this.document, required this.onDelete});

  final Document document;
  final VoidCallback onDelete;

  String get _size {
    final kb = document.sizeBytes / 1024;
    return kb < 1 ? '${document.sizeBytes} B' : '${kb.toStringAsFixed(1)} KB';
  }

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Row(
        children: [
          const Icon(Icons.description_outlined, color: AppColors.primary),
          AppSpacing.gapMd,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(document.title, style: AppTextStyles.bodyMedium),
                Text(
                  '$_size · ${document.status.name}',
                  style: AppTextStyles.caption,
                ),
              ],
            ),
          ),
          AppIconButton(
            icon: Icons.delete_outline,
            tooltip: 'Delete',
            onPressed: onDelete,
          ),
        ],
      ),
    );
  }
}

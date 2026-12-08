import 'package:flutter/material.dart';

import '../custom_views/custom_views.dart';
import '../data/app_exception.dart';
import '../data/models/workspace.dart';
import '../data/workspace_repository.dart';

/// Asks for a name and creates the workspace. Returns it, or null if cancelled.
class CreateWorkspaceDialog extends StatefulWidget {
  const CreateWorkspaceDialog._(this.repository);

  final WorkspaceRepository repository;

  static Future<Workspace?> show(
    BuildContext context,
    WorkspaceRepository repository,
  ) => showDialog<Workspace>(
    context: context,
    builder: (_) => CreateWorkspaceDialog._(repository),
  );

  @override
  State<CreateWorkspaceDialog> createState() => _CreateWorkspaceDialogState();
}

class _CreateWorkspaceDialogState extends State<CreateWorkspaceDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving || !_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final workspace = await widget.repository.create(_name.text);
      if (mounted) Navigator.of(context).pop(workspace);
    } on AppException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New workspace'),
      content: Form(
        key: _formKey,
        child: SizedBox(
          width: 360,
          child: AppTextField(
            controller: _name,
            label: 'Name',
            hint: 'e.g. Thesis notes',
            autofocus: true,
            maxLength: Workspace.nameMaxLength,
            errorText: _error,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            // Mirrors the database check for a quick message. The database
            // still enforces the rule, whatever the app sends.
            validator: (v) =>
                (v == null || v.trim().isEmpty) ? 'Enter a name' : null,
          ),
        ),
      ),
      actions: [
        AppButton.text(
          label: 'Cancel',
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
        ),
        AppButton(
          label: 'Create',
          expand: false,
          isLoading: _saving,
          onPressed: _submit,
        ),
      ],
    );
  }
}

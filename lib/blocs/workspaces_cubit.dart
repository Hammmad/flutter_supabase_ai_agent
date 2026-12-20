import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../data/app_exception.dart';
import '../data/models/profile.dart';
import '../data/models/workspace.dart';
import '../data/profile_repository.dart';
import '../data/workspace_repository.dart';

sealed class WorkspacesState {
  const WorkspacesState();
}

final class WorkspacesLoading extends WorkspacesState {
  const WorkspacesLoading();
}

final class WorkspacesLoaded extends WorkspacesState {
  const WorkspacesLoaded(this.profile, this.items);

  final Profile profile;
  final List<Workspace> items;
}

final class WorkspacesFailure extends WorkspacesState {
  const WorkspacesFailure(this.message);

  final String message;
}

/// State of the home screen: who I am and which workspaces I can see.
class WorkspacesCubit extends Cubit<WorkspacesState> {
  WorkspacesCubit(this._profiles, this._workspaces)
    : super(const WorkspacesLoading());

  final ProfileRepository _profiles;
  final WorkspaceRepository _workspaces;

  /// Loads the profile and the workspace list in parallel.
  Future<void> load() async {
    emit(const WorkspacesLoading());
    try {
      final (profile, items) = await (
        _profiles.fetchMine(),
        _workspaces.fetchMine(),
      ).wait;
      emit(WorkspacesLoaded(profile, items));
    } on ParallelWaitError<
      (Profile?, List<Workspace>?),
      (AsyncError?, AsyncError?)
    > catch (e) {
      final cause = e.errors.$1?.error ?? e.errors.$2?.error ?? e;
      emit(WorkspacesFailure(AppException.from(cause).message));
    }
  }

  /// Creates a workspace and adds it to the list. Throws [AppException] so
  /// the dialog can show the error next to the field.
  Future<Workspace> create(String name) async {
    final created = await _workspaces.create(name);
    final current = state;
    if (current is WorkspacesLoaded) {
      emit(WorkspacesLoaded(current.profile, [...current.items, created]));
    }
    return created;
  }
}

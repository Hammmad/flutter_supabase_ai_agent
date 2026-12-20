import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../data/app_exception.dart';
import '../data/document_repository.dart';
import '../data/models/document.dart';

sealed class DocumentsState {
  const DocumentsState();
}

final class DocumentsLoading extends DocumentsState {
  const DocumentsLoading();
}

final class DocumentsLoaded extends DocumentsState {
  const DocumentsLoaded(this.items, {this.uploading = false});

  final List<Document> items;

  /// True while a file is on its way; the upload button shows a spinner.
  final bool uploading;
}

final class DocumentsFailure extends DocumentsState {
  const DocumentsFailure(this.message);

  final String message;
}

/// The documents of one workspace.
class DocumentsCubit extends Cubit<DocumentsState> {
  DocumentsCubit(this._repository, this.workspaceId)
    : super(const DocumentsLoading());

  final DocumentRepository _repository;
  final String workspaceId;

  Future<void> load() async {
    emit(const DocumentsLoading());
    try {
      emit(DocumentsLoaded(await _repository.fetchAll(workspaceId)));
    } on AppException catch (e) {
      emit(DocumentsFailure(e.message));
    }
  }

  /// Uploads a file and puts it at the top of the list. Throws
  /// [AppException] so the page can show a snackbar; the list stays.
  Future<Document> upload(String fileName, Uint8List bytes) async {
    final items = _items;
    emit(DocumentsLoaded(items, uploading: true));
    try {
      final document = await _repository.upload(
        workspaceId: workspaceId,
        fileName: fileName,
        bytes: bytes,
      );
      emit(DocumentsLoaded([document, ...items]));
      return document;
    } catch (_) {
      emit(DocumentsLoaded(items));
      rethrow;
    }
  }

  /// Deletes a document. Throws [AppException]; the list is only changed
  /// after the API confirms.
  Future<void> delete(Document document) async {
    await _repository.delete(document.id);
    emit(DocumentsLoaded(_items.where((d) => d.id != document.id).toList()));
  }

  List<Document> get _items => switch (state) {
    DocumentsLoaded(:final items) => items,
    _ => const [],
  };
}

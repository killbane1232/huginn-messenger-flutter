import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/huginn_messenger.dart';
import 'package:huginn_messenger/src/models/file_storage.dart';
import 'package:huginn_messenger/src/widgets/storage_settings_panel.dart';

class StorageTestService extends MessengerService {
  final selections = <List<String>>[];
  bool fail = false;
  List<StoredFile> files = [
    const StoredFile(
      fileId: 'one',
      filename: 'photo.jpg',
      chunkCount: 2,
      chunkBytes: 1200,
      localPath: '/downloads/photo.jpg',
      downloadBytes: 1000,
      canDelete: true,
    ),
    const StoredFile(
      fileId: 'two',
      filename: 'report.pdf',
      chunkCount: 1,
      chunkBytes: 500,
      localPath: '',
      downloadBytes: 0,
    ),
  ];
  @override
  Future<List<StoredFile>> getPersonalFileStorage() async => files;
  @override
  Future<void> clearPersonalFileChunks(List<String> ids) async {
    if (fail) throw StateError('failed');
    selections.add(ids);
    files = files.where((f) => !ids.contains(f.fileId)).toList();
  }

  @override
  Future<void> deletePersonalDownloads(List<String> ids) =>
      clearPersonalFileChunks(ids);
}

void main() {
  late StorageTestService service;
  setUp(() => service = StorageTestService());
  tearDown(() => service.dispose());

  Future<void> show(WidgetTester tester, {bool chunks = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: FileStorageScreen(service: service, chunks: chunks),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> requestDelete(WidgetTester tester) async {
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'deletes only checked files after confirmation; cancel leaves them intact',
    (tester) async {
      await show(tester);
      expect(
        find.textContaining(
          'chat history, original files and downloaded copies are kept',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('one')));
      await tester.pumpAndSettle();
      await requestDelete(tester);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(service.selections, isEmpty);
      await requestDelete(tester);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(service.selections, [
        ['one'],
      ]);
      expect(find.text('photo.jpg'), findsNothing);
      expect(find.text('report.pdf'), findsOneWidget);
    },
  );
  testWidgets(
    'download list excludes files without downloaded copies and supports retry',
    (tester) async {
      service.files.add(
        const StoredFile(
          fileId: 'original',
          filename: 'private.txt',
          chunkCount: 0,
          chunkBytes: 0,
          localPath: '/private.txt',
          downloadBytes: 15,
          status: DownloadStatus.original,
        ),
      );
      await show(tester, chunks: false);
      expect(find.text('private.txt'), findsOneWidget);
      expect(find.textContaining('Protected copy'), findsOneWidget);
      expect(find.text('report.pdf'), findsNothing);
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      service.fail = true;
      await requestDelete(tester);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(service.selections, isEmpty);
      expect(find.textContaining('Could not delete all'), findsOneWidget);
      expect(find.text('photo.jpg'), findsOneWidget);
      service.fail = false;
      await requestDelete(tester);
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(service.selections, [
        ['one'],
      ]);
      expect(find.text('photo.jpg'), findsNothing);
      expect(find.text('private.txt'), findsOneWidget);
      expect(find.text('Select all'), findsNothing);
    },
  );
}

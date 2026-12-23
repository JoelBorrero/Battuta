import 'package:battuta/core/database/app_database.dart';
import 'package:battuta/core/database/database_providers.dart';
import 'package:battuta/features/repertoire/data/repositories/drift_setlist_repository.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist.dart';
import 'package:battuta/features/repertoire/domain/entities/setlist_item.dart';
import 'package:battuta/features/repertoire/presentation/providers/repertoire_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// A setlist written by a screen that still holds the id a song had before the
/// first sync renamed it.
void renamedSongTests() {
  group('a song the first sync renamed', () {
    late AppDatabase db;
    late ProviderContainer container;

    SetlistItem item(String id, String songId) =>
        SetlistItem(id: id, songId: songId, orderIndex: 0);

    Setlist setlist(List<SetlistItem> items) => Setlist(
      id: 'list',
      title: 'Set',
      items: items,
      createdAt: DateTime(2026),
      updatedAt: DateTime(2026),
    );

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      db.renamedSongIds['song_1'] = 'new-id';
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          setlistRepositoryProvider.overrideWithValue(
            DriftSetlistRepository(db),
          ),
        ],
      );
    });
    tearDown(() async {
      container.dispose();
      await db.close();
    });

    SetlistsNotifier notifier() => container.read(setlistsProvider.notifier);

    Future<List<String>> songIds() async {
      final stored = await DriftSetlistRepository(db).getSetlistById('list');
      return [
        for (final i in stored.getOrElse((f) => fail(f.message)).items)
          i.songId,
      ];
    }

    test('is stored under its new id, other entries as they are', () async {
      final saved = await DriftSetlistRepository(db)
          .saveSetlist(setlist([item('a', 'song_1'), item('b', 'not-here')]));

      expect(
        saved.getOrElse((f) => fail(f.message)).items.map((i) => i.songId),
        ['new-id', 'not-here'],
      );
      expect(await songIds(), ['new-id', 'not-here']);
    });

    test('is not added again through its old id', () async {
      await notifier().createSetlist(setlist([item('a', 'new-id')]));

      await notifier().addItem('list', item('b', 'song_1'));
      expect(await songIds(), ['new-id']);

      await notifier().addItem('list', item('c', 'other'));
      await notifier().addItem('list', item('d', 'other'));
      expect(await songIds(), ['new-id', 'other']);
    });

    test('an entry put back under its old id is never dropped', () async {
      await notifier().createSetlist(setlist([item('a', 'new-id')]));

      // What Undo does with the entry it took out before the rename.
      await notifier().changeItems(
        'list',
        (items) => [...items, item('b', 'song_1')],
      );

      expect(await songIds(), ['new-id', 'new-id']);
    });
  });
}

void main() {
  renamedSongTests();

  late AppDatabase db;
  late DriftSetlistRepository repository;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repository = DriftSetlistRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  group('DriftSetlistRepository (Offline Airplane Mode)', () {
    test('performs full setlist CRUD operations offline', () async {
      final now = DateTime.now();
      final setlist = Setlist(
        id: 'set-easter',
        title: 'Easter Sunday',
        description: 'Sunrise outdoor service',
        eventDate: now,
        items: [
          const SetlistItem(
            id: 'item-1',
            songId: 'song-1',
            orderIndex: 0,
            keyOverride: 'D',
            tempoOverride: 75,
            notes: 'Acoustic intro',
          ),
          const SetlistItem(
            id: 'item-2',
            songId: 'song-2',
            orderIndex: 1,
            notes: 'Segues directly without pause',
          ),
        ],
        tags: const ['Easter', 'Acoustic'],
        createdAt: now,
        updatedAt: now,
      );

      // Save
      final saveResult = await repository.saveSetlist(setlist);
      expect(saveResult.isRight(), isTrue);

      // Retrieve
      final getResult = await repository.getSetlistById('set-easter');
      expect(getResult.isRight(), isTrue);

      final retrieved = getResult.getOrElse((_) => throw 'Failed');
      expect(retrieved.id, equals(setlist.id));
      expect(retrieved.title, equals('Easter Sunday'));
      expect(retrieved.songCount, equals(2));
      expect(retrieved.items.first.keyOverride, equals('D'));
      expect(retrieved.items.first.tempoOverride, equals(75));
      expect(
        retrieved.items.last.notes,
        equals('Segues directly without pause'),
      );

      // Update
      final updated = setlist.copyWith(title: 'Easter Sunday - 2nd Service');
      await repository.saveSetlist(updated);

      final reloaded = (await repository.getSetlistById('set-easter'))
          .getOrElse((_) => throw 'Failed');
      expect(reloaded.title, equals('Easter Sunday - 2nd Service'));

      // Delete
      final deleteResult = await repository.deleteSetlist('set-easter');
      expect(deleteResult.isRight(), isTrue);

      final notFound = await repository.getSetlistById('set-easter');
      expect(notFound.isLeft(), isTrue);
    });

    test('watchAllSetlists streams reactive updates', () async {
      final stream = repository.watchAllSetlists();
      final listEmissions = <List<Setlist>>[];
      final sub = stream.listen(listEmissions.add);

      await pumpEventQueue();
      expect(listEmissions.last, isEmpty);

      final now = DateTime.now();
      await repository.saveSetlist(
        Setlist(id: 'set-1', title: 'Set 1', createdAt: now, updatedAt: now),
      );

      await pumpEventQueue();
      expect(listEmissions.last.length, equals(1));
      expect(listEmissions.last.first.title, equals('Set 1'));

      await sub.cancel();
    });
  });
}

import 'package:duanju_app/models.dart';
import 'package:duanju_app/preference_profile.dart';
import 'package:flutter_test/flutter_test.dart';

Drama drama(String id, String category) => Drama(
  id: id,
  source: 'hongguo',
  title: id,
  category: category,
  tags: [category],
);

void main() {
  final pool = [
    for (var i = 0; i < 30; i++) drama('a$i', '都市'),
    for (var i = 0; i < 30; i++) drama('b$i', '古装'),
    for (var i = 0; i < 30; i++) drama('c$i', '悬疑'),
  ];

  test('different seeds give different order', () {
    final profile = PreferenceProfile.fromLibrary(
      history: const [],
      favorites: const [],
    );
    final first = profile.rank(pool, seed: 1).map((d) => d.id).toList();
    final second = profile.rank(pool, seed: 2).map((d) => d.id).toList();
    expect(first, isNot(second));
    expect(first.toSet(), second.toSet());
  });

  test('seen ids are excluded', () {
    final profile = PreferenceProfile.fromLibrary(
      history: [
        WatchEntry(
          drama: drama('a0', '都市'),
          episode: 5,
          position: 10,
          duration: 100,
          updatedAt: DateTime.now(),
        ),
      ],
      favorites: [drama('b0', '古装')],
    );
    final ranked = profile.rank(pool, seed: 7);
    expect(ranked.map((d) => d.id), isNot(contains('a0')));
    expect(ranked.map((d) => d.id), isNot(contains('b0')));
  });

  test('preferred category leads but does not fill the feed', () {
    final profile = PreferenceProfile.fromLibrary(
      history: [
        for (var i = 0; i < 8; i++)
          WatchEntry(
            drama: drama('watched$i', '都市'),
            episode: 20,
            position: 90,
            duration: 100,
            updatedAt: DateTime.now(),
          ),
      ],
      favorites: const [],
    );
    var preferredInTop10 = 0;
    for (var seed = 0; seed < 20; seed++) {
      final top10 = profile.rank(pool, seed: seed).take(10).toList();
      preferredInTop10 += top10.where((d) => d.category == '都市').length;
      expect(top10.any((d) => d.category != '都市'), isTrue);
    }
    expect(preferredInTop10 / 20, greaterThan(10 / 3));
  });

  test('quick skips lower weight', () {
    final base = PreferenceProfile.fromLibrary(
      history: const [],
      favorites: const [],
    );
    final skipped = PreferenceProfile.fromLibrary(
      history: const [],
      favorites: const [],
      skipCounts: const {'a1': 3},
    );
    expect(
      skipped.weightFor(drama('a1', '都市')),
      lessThan(base.weightFor(drama('a1', '都市'))),
    );
  });
}

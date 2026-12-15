import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

class PreferenceProfile {
  PreferenceProfile({
    required this.categoryWeights,
    required this.tagWeights,
    required this.seenIds,
    required this.recentIds,
    this.skipCounts = const {},
  });

  final Map<String, double> categoryWeights;
  final Map<String, double> tagWeights;
  final Set<String> seenIds;
  final Set<String> recentIds;
  final Map<String, int> skipCounts;

  factory PreferenceProfile.fromLibrary({
    required List<WatchEntry> history,
    required List<Drama> favorites,
    Map<String, int> skipCounts = const {},
    DateTime? now,
  }) {
    final categories = <String, double>{};
    final tags = <String, double>{};
    final seen = <String>{};
    final recent = <String>{};
    final at = now ?? DateTime.now();
    void add(Drama drama, double weight) {
      if (drama.category.isNotEmpty) {
        categories.update(
          drama.category,
          (value) => value + weight,
          ifAbsent: () => weight,
        );
      }
      for (final tag in drama.tags) {
        tags.update(
          tag,
          (value) => value + weight * 0.6,
          ifAbsent: () => weight * 0.6,
        );
      }
    }

    for (final entry in history) {
      seen.add(entry.drama.id);
      final ageDays = at.difference(entry.updatedAt).inDays;
      if (ageDays <= 14) recent.add(entry.drama.id);
      final depth = entry.episode.clamp(1, 30) / 6;
      final progress = entry.duration > 0
          ? (entry.position / entry.duration).clamp(0.0, 1.0)
          : 0.0;
      final recency = ageDays <= 7
          ? 1.5
          : ageDays <= 30
          ? 1.0
          : 0.5;
      add(entry.drama, (0.5 + depth + progress) * recency);
    }
    for (final drama in favorites) {
      seen.add(drama.id);
      add(drama, 3.0);
    }
    return PreferenceProfile(
      categoryWeights: categories,
      tagWeights: tags,
      seenIds: seen,
      recentIds: recent,
      skipCounts: skipCounts,
    );
  }

  double weightFor(Drama drama) {
    var weight = 1.0;
    weight += (categoryWeights[drama.category] ?? 0).clamp(0, 12) * 0.55;
    for (final tag in drama.tags) {
      weight += (tagWeights[tag] ?? 0).clamp(0, 8) * 0.3;
    }
    final skips = skipCounts[drama.id] ?? 0;
    if (skips > 0) weight /= 1 + skips * 1.5;
    return weight.clamp(0.05, 30);
  }

  List<Drama> rank(List<Drama> items, {required int seed}) {
    final random = Random(seed);
    final unique = <String, Drama>{};
    for (final item in items) {
      if (item.id.isEmpty || seenIds.contains(item.id)) continue;
      unique.putIfAbsent(item.id, () => item);
    }
    final scored = [
      for (final item in unique.values)
        (item, pow(random.nextDouble(), 1 / weightFor(item)).toDouble()),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    final ranked = [for (final entry in scored) entry.$1];
    for (var i = 2; i < ranked.length; i++) {
      final category = ranked[i].category;
      if (category.isEmpty ||
          ranked[i - 1].category != category ||
          ranked[i - 2].category != category) {
        continue;
      }
      final swap = ranked.indexWhere(
        (item) => item.category != category,
        i + 1,
      );
      if (swap > i) {
        final moved = ranked.removeAt(swap);
        ranked.insert(i, moved);
      }
    }
    return ranked;
  }
}

int freshFeedSeed() =>
    DateTime.now().microsecondsSinceEpoch ^ Random().nextInt(1 << 31);

class FeedSkipStore {
  FeedSkipStore(this._preferences);

  static const _key = 'recommendFeedSkips';
  final SharedPreferences _preferences;

  Map<String, int> load() {
    try {
      final decoded = jsonDecode(_preferences.getString(_key) ?? '{}');
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          entry.key.toString(): (entry.value as num?)?.toInt() ?? 0,
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> recordSkip(String dramaId) async {
    if (dramaId.isEmpty) return;
    final counts = load();
    counts[dramaId] = (counts[dramaId] ?? 0) + 1;
    if (counts.length > 500) {
      final entries = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      counts
        ..clear()
        ..addEntries(entries.take(500));
    }
    await _preferences.setString(_key, jsonEncode(counts));
  }
}

import 'dart:async';

import 'package:flutter/material.dart';

import 'core_bridge.dart';
import 'detail_screen.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';
import 'player_screen.dart';
import 'preference_profile.dart';

class RecommendFeedScreen extends StatefulWidget {
  const RecommendFeedScreen({
    super.key,
    required this.repository,
    required this.store,
  });

  final AppRepository repository;
  final LocalStore store;

  @override
  State<RecommendFeedScreen> createState() => _RecommendFeedScreenState();
}

class _RecommendFeedScreenState extends State<RecommendFeedScreen> {
  final _pageController = PageController();
  final _details = <String, DramaDetail>{};
  List<Drama> _items = [];
  int _current = 0;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  DateTime _pageShownAt = DateTime.now();
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _generation++;
    _pageController.dispose();
    unawaited(widget.repository.cancelRecommendations());
    super.dispose();
  }

  PreferenceProfile _profile() => PreferenceProfile.fromLibrary(
    history: widget.store.history,
    favorites: widget.store.favorites,
    skipCounts: FeedSkipStore(widget.store.preferences).load(),
  );

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.repository.cancelRecommendations();
      final page = await widget.repository
          .recommendations('short_play')
          .timeout(const Duration(seconds: 25));
      final pool = page.items;
      if (!mounted || generation != _generation) return;
      final ranked = _profile().rank(pool, seed: freshFeedSeed());
      setState(() {
        _items = ranked;
        _current = 0;
        _loading = false;
        _pageShownAt = DateTime.now();
      });
      if (ranked.isNotEmpty) unawaited(_prepare(0));
      if (page.hasMore) unawaited(_loadMore());
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loading) return;
    _loadingMore = true;
    try {
      final page = await widget.repository
          .recommendations('short_play', more: true)
          .timeout(const Duration(seconds: 25));
      if (!mounted) return;
      final known = _items.map((item) => item.id).toSet();
      final fresh = _profile()
          .rank(page.items, seed: freshFeedSeed())
          .where((item) => !known.contains(item.id))
          .toList();
      if (fresh.isNotEmpty) setState(() => _items = [..._items, ...fresh]);
    } catch (_) {
    } finally {
      _loadingMore = false;
    }
  }

  Future<void> _prepare(int index) async {
    for (final target in [index, index + 1]) {
      if (target < 0 || target >= _items.length) continue;
      final drama = _items[target];
      if (_details.containsKey(drama.id)) continue;
      try {
        final detail = await widget.repository.detail(drama);
        if (!mounted) return;
        _details[drama.id] = detail;
        if (target == index + 1 && detail.episodes.isNotEmpty) {
          unawaited(
            widget.repository.preload(detail.drama, detail.episodes.first),
          );
        }
        if (target == _current) setState(() {});
      } catch (_) {}
    }
    final keep = {
      if (_current < _items.length) _items[_current].id,
      if (_current + 1 < _items.length) _items[_current + 1].id,
    };
    _details.removeWhere((id, _) => !keep.contains(id));
  }

  void _onPageChanged(int index) {
    final dwell = DateTime.now().difference(_pageShownAt);
    if (_current < _items.length &&
        index != _current &&
        dwell < const Duration(seconds: 3)) {
      unawaited(
        FeedSkipStore(widget.store.preferences).recordSkip(_items[_current].id),
      );
    }
    setState(() {
      _current = index;
      _pageShownAt = DateTime.now();
    });
    unawaited(_prepare(index));
    if (index >= _items.length - 3) unawaited(_loadMore());
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(child: CircularProgressIndicator(color: Colors.white)),
      );
    }
    if (_items.isEmpty) {
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _error ?? '暂无推荐',
                style: const TextStyle(color: Colors.white),
              ),
              const SizedBox(height: 12),
              FilledButton(onPressed: _load, child: const Text('重试')),
            ],
          ),
        ),
      );
    }
    return PageView.builder(
      controller: _pageController,
      scrollDirection: Axis.vertical,
      itemCount: _items.length,
      onPageChanged: _onPageChanged,
      itemBuilder: (context, index) {
        final drama = _items[index];
        final detail = _details[drama.id];
        final active = index == _current && detail != null;
        return Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: Colors.black),
            if (active)
              PlayerScreen(
                key: ValueKey('feed-player-${drama.id}'),
                detail: detail,
                initialIndex: resumeEpisodeIndex(
                  detail.episodes,
                  widget.store.watched(drama.id),
                ),
                repository: widget.repository,
                store: widget.store,
              )
            else if (drama.cover.isNotEmpty)
              Image.network(
                drama.cover,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const SizedBox.shrink(),
              ),
            Positioned(
              right: 12,
              bottom: 190,
              child: AnimatedBuilder(
                animation: widget.store,
                builder: (context, _) {
                  final favorite = widget.store.isFavorite(drama.id);
                  return IconButton.filled(
                    onPressed: () => widget.store.toggleFavorite(drama),
                    icon: Icon(
                      favorite ? Icons.favorite : Icons.favorite_border,
                    ),
                  );
                },
              ),
            ),
            Positioned(
              left: 16,
              right: 76,
              bottom: 110,
              child: InkWell(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => DetailScreen(
                      drama: drama,
                      repository: widget.repository,
                      store: widget.store,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      drama.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        shadows: [Shadow(blurRadius: 6)],
                      ),
                    ),
                    if (drama.tags.isNotEmpty || drama.category.isNotEmpty)
                      Text(
                        [
                          drama.category,
                          ...drama.tags.take(3),
                        ].where((tag) => tag.isNotEmpty).join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white70,
                          shadows: [Shadow(blurRadius: 6)],
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';

import 'content_filter.dart';
import 'core_bridge.dart';
import 'detail_screen.dart';
import 'follow_state.dart';
import 'local_store.dart';
import 'models.dart';
import 'player_screen.dart';
import 'preference_profile.dart';

enum _FeedTab {
  follow('关注'),
  comic('漫剧'),
  live('真人剧'),
  recommend('推荐');

  const _FeedTab(this.label);
  final String label;
}

const _comicGenre = 'comic_series';
const _liveGenre = 'short_play';

bool? _isComicDrama(Drama drama) {
  final text = [drama.category, ...drama.tags].join(' ');
  if (text.contains('漫剧') ||
      text.contains('动漫') ||
      text.contains('动画') ||
      text.contains('二次元')) {
    return true;
  }
  if (text.contains('真人')) return false;
  return null;
}

List<Drama> interleaveByShare(
  List<Drama> comic,
  List<Drama> live,
  double comicShare,
) {
  final result = <Drama>[];
  final seen = <String>{};
  var comicIndex = 0;
  var liveIndex = 0;
  var comicPicked = 0;
  while (comicIndex < comic.length || liveIndex < live.length) {
    final wantComic =
        liveIndex >= live.length ||
        (comicIndex < comic.length &&
            comicShare * (result.length + 1) > comicPicked);
    final next = wantComic ? comic[comicIndex++] : live[liveIndex++];
    if (wantComic) comicPicked++;
    if (seen.add(next.id)) result.add(next);
  }
  return result;
}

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
  bool _scrolling = false;
  DateTime _scrollEndedAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _loadingMore = false;
  String? _error;
  DateTime _pageShownAt = DateTime.now();
  int _generation = 0;
  _FeedTab _tab = _FeedTab.recommend;
  final _liked = <String>{};
  final _expanded = <String>{};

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

  double _comicShare() {
    var comic = 0.0;
    var live = 0.0;
    void add(Drama drama, double weight) {
      final isComic = _isComicDrama(drama);
      if (isComic == null) return;
      if (isComic) {
        comic += weight;
      } else {
        live += weight;
      }
    }

    for (final entry in widget.store.history) {
      add(entry.drama, 0.5 + entry.episode.clamp(1, 30) / 6);
    }
    for (final drama in widget.store.favorites) {
      add(drama, 3.0);
    }
    if (comic + live == 0) return 0.5;
    return ((comic + 2) / (comic + live + 4)).clamp(0.15, 0.85);
  }

  Future<CatalogPage?> _fetch(String genre, {bool more = false}) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        return await widget.repository
            .recommendations(genre, more: more)
            .timeout(const Duration(seconds: 40));
      } catch (_) {
        if (attempt == 2) return null;
        await Future<void>.delayed(Duration(seconds: attempt + 1));
      }
    }
    return null;
  }

  Future<(List<Drama>, bool)> _fetchRanked({bool more = false}) async {
    final profile = _profile();
    List<Drama> rank(CatalogPage? page) => page == null
        ? const []
        : profile.rank(withoutAdultDramas(page.items), seed: freshFeedSeed());
    switch (_tab) {
      case _FeedTab.follow:
        return (
          profile.rank(widget.store.favorites, seed: freshFeedSeed()),
          false,
        );
      case _FeedTab.comic:
        final page = await _fetch(_comicGenre, more: more);
        return (rank(page), page?.hasMore ?? false);
      case _FeedTab.live:
        final page = await _fetch(_liveGenre, more: more);
        return (rank(page), page?.hasMore ?? false);
      case _FeedTab.recommend:
        final pages = await Future.wait([
          _fetch(_comicGenre, more: more),
          _fetch(_liveGenre, more: more),
        ]);
        return (
          interleaveByShare(rank(pages[0]), rank(pages[1]), _comicShare()),
          pages.any((page) => page?.hasMore ?? false),
        );
    }
  }

  void _selectTab(_FeedTab tab) {
    if (tab == _tab) return;
    setState(() {
      _tab = tab;
      _items = [];
      _details.clear();
      _current = 0;
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.repository.cancelRecommendations();
      final (ranked, hasMore) = await _fetchRanked();
      if (!mounted || generation != _generation) return;
      if (ranked.isEmpty) throw StateError('网络有点慢，推荐没加载出来，点重试再试一次');
      setState(() {
        _items = ranked;
        _current = 0;
        _loading = false;
        _pageShownAt = DateTime.now();
      });
      unawaited(_prepare(0));
      if (hasMore) unawaited(_loadMore());
    } catch (error) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _loading = false;
        _error = '网络有点慢，推荐没加载出来，点重试再试一次';
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _loading) return;
    final generation = _generation;
    _loadingMore = true;
    try {
      final (ranked, _) = await _fetchRanked(more: true);
      if (!mounted || generation != _generation) return;
      final known = _items.map((item) => item.id).toSet();
      final fresh = ranked.where((item) => !known.contains(item.id)).toList();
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

  Widget _topTabs() {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
        child: Row(
          children: [
            const Icon(Icons.menu, color: Colors.white, size: 26),
            const Spacer(),
            for (final tab in _FeedTab.values)
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _selectTab(tab),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        tab.label,
                        style: TextStyle(
                          color: tab == _tab ? Colors.white : Colors.white60,
                          fontSize: 18,
                          fontWeight: tab == _tab
                              ? FontWeight.w700
                              : FontWeight.w500,
                          shadows: const [Shadow(blurRadius: 6)],
                        ),
                      ),
                      const SizedBox(height: 5),
                      Container(
                        width: 24,
                        height: 3,
                        decoration: BoxDecoration(
                          color: tab == _tab
                              ? Colors.white
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            const Spacer(),
            const Icon(Icons.search, color: Colors.white, size: 27),
          ],
        ),
      ),
    );
  }

  Widget _railButton(
    IconData icon,
    String label, {
    VoidCallback? onTap,
    Color color = Colors.white,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 9),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              color: color,
              size: 36,
              shadows: const [Shadow(blurRadius: 8)],
            ),
            if (label.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  shadows: [Shadow(blurRadius: 6)],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _openDetail(Drama drama) {
    if (_scrolling ||
        DateTime.now().difference(_scrollEndedAt) <
            const Duration(milliseconds: 350)) {
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DetailScreen(
          drama: drama,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
  }

  Future<void> _openFull(Drama drama) async {
    if (_scrolling ||
        DateTime.now().difference(_scrollEndedAt) <
            const Duration(milliseconds: 350)) {
      return;
    }
    var detail = _details[drama.id];
    detail ??= await widget.repository.detail(drama);
    if (!mounted) return;
    _details[drama.id] = detail;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          detail: detail!,
          initialIndex: resumeEpisodeIndex(
            detail.episodes,
            widget.store.watched(drama.id),
          ),
          repository: widget.repository,
          store: widget.store,
          fullMode: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildBody(),
        Positioned(top: 0, left: 0, right: 0, child: _topTabs()),
      ],
    );
  }

  Widget _buildBody() {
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
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollStartNotification) {
          _scrolling = true;
        } else if (notification is ScrollEndNotification) {
          _scrolling = false;
          _scrollEndedAt = DateTime.now();
        }
        return false;
      },
      child: PageView.builder(
        controller: _pageController,
        scrollDirection: Axis.vertical,
        allowImplicitScrolling: true,
        physics: const PageScrollPhysics(parent: ClampingScrollPhysics()),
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
                  feedMode: true,
                )
              else if (drama.cover.isNotEmpty)
                Image.network(
                  drama.cover,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
              Positioned(
                right: 10,
                bottom: 150,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedBuilder(
                      animation: widget.store,
                      builder: (context, _) {
                        final favorite = widget.store.isFavorite(drama.id);
                        return _railButton(
                          favorite ? Icons.star : Icons.star_border,
                          '',
                          color: favorite
                              ? const Color(0xFFFFC107)
                              : Colors.white,
                          onTap: () => widget.store.toggleFavorite(drama),
                        );
                      },
                    ),
                    _railButton(Icons.mode_comment, ''),
                    _railButton(
                      _liked.contains(drama.id)
                          ? Icons.favorite
                          : Icons.favorite_border,
                      '',
                      color: _liked.contains(drama.id)
                          ? const Color(0xFFFF2C55)
                          : Colors.white,
                      onTap: () => setState(() {
                        _liked.contains(drama.id)
                            ? _liked.remove(drama.id)
                            : _liked.add(drama.id);
                      }),
                    ),
                    _railButton(Icons.reply, '分享'),
                  ],
                ),
              ),
              Positioned(
                left: 14,
                right: 76,
                bottom: 138,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      onTap: () => _openDetail(drama),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              drama.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 19,
                                fontWeight: FontWeight.w700,
                                shadows: [Shadow(blurRadius: 6)],
                              ),
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right,
                            color: Colors.white,
                            size: 22,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final tag in [
                          drama.category,
                          ...drama.tags,
                        ].where((t) => t.isNotEmpty).take(3))
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              tag,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    GestureDetector(
                      onTap: () => setState(() {
                        _expanded.contains(drama.id)
                            ? _expanded.remove(drama.id)
                            : _expanded.add(drama.id);
                      }),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text:
                                  '第${(detail == null ? 0 : resumeEpisodeIndex(detail.episodes, widget.store.watched(drama.id))) + 1}集 | ${drama.description.isNotEmpty ? drama.description : (detail?.drama.description ?? '')} ',
                            ),
                            TextSpan(
                              text: _expanded.contains(drama.id) ? '收起' : '展开',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        maxLines: _expanded.contains(drama.id) ? 4 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          shadows: [Shadow(blurRadius: 6)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Positioned(
                left: 12,
                right: 12,
                bottom: 76,
                child: GestureDetector(
                  onTap: () => _openFull(drama),
                  child: Container(
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF2A2A2A),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.play_circle_fill,
                          color: Colors.white,
                          size: 22,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '观看完整${_isComicDrama(drama) == true ? '漫剧' : '剧'} · 全${detail?.episodes.length ?? drama.episodes}集',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const Icon(Icons.chevron_right, color: Colors.white70),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// TMDB 网关 —— 对应原版 `TmdbGateway` / `TmdbClient` / `TmdbDetail` /
/// `TmdbEpisodeDetail` / `TmdbException` / `TmdbConfigurationException`
/// （类名与文案逐字取自 AOT 串池）。
///
/// 证据：
/// * 主机 `https://api.themoviedb.org/3/`、图片 `https://image.tmdb.org/t/p/` + `w500`；
/// * 详情 `append_to_response=credits,images,external_ids`；
/// * 电影搜索按 `primary_release_year`、剧集按 `first_air_date_year`；
/// * tv 详情缓存键前缀 `scrape:tmdb:tv:`（剧集每集都要查同一部剧，故只缓存 tv）；
/// * 异常文案 `A TMDB API key is required.` / `TMDB request failed (…) /
///   TMDB returned invalid JSON.`。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

class TmdbConfigurationException implements Exception {
  const TmdbConfigurationException(this.message);
  final String message;

  static const String missingApiKey = 'A TMDB API key is required.';

  @override
  String toString() => message;
}

class TmdbException implements Exception {
  const TmdbException(this.message);
  final String message;

  @override
  String toString() => message;
}

class TmdbPerson {
  const TmdbPerson({
    required this.name,
    this.role,
    this.character,
    this.profilePath,
  });

  final String name;
  final String? role;
  final String? character;
  final String? profilePath;

  Map<String, dynamic> toJson() => {
        'name': name,
        if (role != null) 'role': role,
        if (character != null) 'character': character,
        if (profilePath != null) 'profilePath': profilePath,
      };
}

class TmdbDetail {
  const TmdbDetail({
    required this.tmdbId,
    required this.title,
    this.originalTitle,
    this.year,
    this.overview,
    this.rating,
    this.posterPath,
    this.backdropPath,
    this.imdbId,
    this.runtimeMinutes,
    this.isSeries = false,
    this.people = const [],
  });

  final String tmdbId;
  final String title;
  final String? originalTitle;
  final int? year;
  final String? overview;
  final double? rating;
  final String? posterPath;
  final String? backdropPath;
  final String? imdbId;
  final int? runtimeMinutes;
  final bool isSeries;
  final List<TmdbPerson> people;
}

class TmdbEpisodeDetail {
  const TmdbEpisodeDetail({
    required this.name,
    this.overview,
    this.airDate,
    this.stillPath,
    this.rating,
    this.runtimeMinutes,
  });

  final String name;
  final String? overview;
  final DateTime? airDate;
  final String? stillPath;
  final double? rating;
  final int? runtimeMinutes;
}

/// 图片 URL 组装（`https://image.tmdb.org/t/p/w500…`）。
String tmdbImageUrl(String? path, {String size = 'w500'}) =>
    path == null || path.isEmpty ? '' : 'https://image.tmdb.org/t/p/$size$path';

/// 网关抽象（刮削管线注入用；测试打本地假实现）。
abstract class TmdbGateway {
  Future<TmdbDetail?> searchMovie(String query, {int? year});
  Future<TmdbDetail> movieDetail(String tmdbId);
  Future<TmdbDetail?> searchTv(String query, {int? year});
  Future<TmdbDetail> tvDetail(String tmdbId);
  Future<TmdbEpisodeDetail?> episodeDetail(
      String tmdbId, int season, int episode);
}

class HttpTmdbGateway implements TmdbGateway {
  HttpTmdbGateway({
    required this.apiKey,
    http.Client? client,
    this.language = 'zh-CN',
  }) : _client = client ?? http.Client() {
    if (apiKey.isEmpty) throw const TmdbConfigurationException(TmdbConfigurationException.missingApiKey);
  }

  final String apiKey;
  final String language;
  final http.Client _client;

  static const String host = 'https://api.themoviedb.org/3/';
  static const String imageHost = 'https://image.tmdb.org/t/p/';
  static const String tvCachePrefix = 'scrape:tmdb:tv:';

  /// tv 详情内存缓存（键 `scrape:tmdb:tv:<id>`）——同一部剧的每一集都会来查。
  final Map<String, TmdbDetail> _tvCache = {};

  Uri _uri(String path, [Map<String, String>? query]) => Uri.parse(host)
      .resolve(path)
      .replace(queryParameters: {
        'api_key': apiKey,
        'language': language,
        ...?query,
      });

  Future<Map<String, dynamic>> _getJson(String path,
      [Map<String, String>? query]) async {
    final response = await _client
        .get(_uri(path, query))
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw TmdbException('TMDB request failed (${response.statusCode}).');
    }
    // TMDB 恒以 UTF-8 返回（响应头不带 charset，按 bodyBytes 显式解码）。
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const TmdbException('TMDB returned invalid JSON.');
    }
    return decoded;
  }

  @override
  Future<TmdbDetail?> searchMovie(String query, {int? year}) async {
    final data = await _getJson('search/movie', {
      'query': query,
      if (year != null) 'primary_release_year': '$year',
    });
    final results = (data['results'] as List?) ?? const [];
    if (results.isEmpty) return null;
    final row = results.first as Map;
    return TmdbDetail(
      tmdbId: '${row['id']}',
      title: (row['title'] ?? row['name'] ?? query).toString(),
      year: _yearOf(row['release_date']),
      posterPath: row['poster_path']?.toString(),
      isSeries: false,
    );
  }

  @override
  Future<TmdbDetail> movieDetail(String tmdbId) async {
    final data =
        await _getJson('movie/$tmdbId', {'append_to_response': 'credits,images,external_ids'});
    return _detailOf(data, isSeries: false);
  }

  @override
  Future<TmdbDetail?> searchTv(String query, {int? year}) async {
    final data = await _getJson('search/tv', {
      'query': query,
      if (year != null) 'first_air_date_year': '$year',
    });
    final results = (data['results'] as List?) ?? const [];
    if (results.isEmpty) return null;
    final row = results.first as Map;
    return TmdbDetail(
      tmdbId: '${row['id']}',
      title: (row['name'] ?? query).toString(),
      year: _yearOf(row['first_air_date']),
      posterPath: row['poster_path']?.toString(),
      isSeries: true,
    );
  }

  @override
  Future<TmdbDetail> tvDetail(String tmdbId) async {
    final cached = _tvCache['$tvCachePrefix$tmdbId'];
    if (cached != null) return cached;
    final data =
        await _getJson('tv/$tmdbId', {'append_to_response': 'credits,images,external_ids'});
    final detail = _detailOf(data, isSeries: true);
    _tvCache['$tvCachePrefix$tmdbId'] = detail;
    return detail;
  }

  @override
  Future<TmdbEpisodeDetail?> episodeDetail(
      String tmdbId, int season, int episode) async {
    try {
      final data = await _getJson('tv/$tmdbId/season/$season/episode/$episode');
      return TmdbEpisodeDetail(
        name: (data['name'] ?? '').toString(),
        overview: data['overview']?.toString(),
        airDate: DateTime.tryParse('${data['air_date'] ?? ''}'),
        stillPath: data['still_path']?.toString(),
        rating: (data['vote_average'] as num?)?.toDouble(),
        runtimeMinutes: (data['runtime'] as num?)?.toInt(),
      );
    } on TmdbException {
      return null;
    }
  }

  TmdbDetail _detailOf(Map data, {required bool isSeries}) {
    final credits = (data['credits'] as Map?) ?? const {};
    final externalIds = (data['external_ids'] as Map?) ?? const {};
    final people = <TmdbPerson>[
      for (final cast in ((credits['cast'] as List?) ?? const []).take(20))
        TmdbPerson(
          name: '${(cast as Map)['name'] ?? ''}',
          character: cast['character']?.toString(),
          profilePath: cast['profile_path']?.toString(),
        ),
      for (final crew in ((credits['crew'] as List?) ?? const [])) 
        if ('${(crew as Map)['job'] ?? ''}' == 'Director' ||
            '${crew['department'] ?? ''}' == 'Directing')
          TmdbPerson(
            name: '${crew['name'] ?? ''}',
            role: 'Director',
            profilePath: crew['profile_path']?.toString(),
          ),
    ];
    final runtime = (data['runtime'] as num?)?.toInt() ??
        (((data['episode_run_time'] as List?) ?? const []).isNotEmpty
            ? int.tryParse(
                '${(data['episode_run_time'] as List).first}')
            : null);
    return TmdbDetail(
      tmdbId: '${data['id']}',
      title: (isSeries ? data['name'] : (data['title'] ?? data['name'] ?? ''))
          .toString(),
      originalTitle: (isSeries
              ? data['original_name']
              : data['original_title'])
          ?.toString(),
      year: _yearOf(isSeries ? data['first_air_date'] : data['release_date']),
      overview: data['overview']?.toString(),
      rating: (data['vote_average'] as num?)?.toDouble(),
      posterPath: data['poster_path']?.toString(),
      backdropPath: data['backdrop_path']?.toString(),
      imdbId: externalIds['imdb_id']?.toString(),
      runtimeMinutes: runtime,
      isSeries: isSeries,
      people: people,
    );
  }

  static int? _yearOf(Object? date) {
    final text = date?.toString() ?? '';
    return text.isEmpty ? null : int.tryParse(text.split('-').first);
  }
}

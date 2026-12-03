import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import '../models/rns_public_node.dart';

typedef RnsNodeProbeFunction = Future<RnsNodeProbe?> Function(RnsPublicNode);

class RnsNodeDirectory {
  RnsNodeDirectory({
    required this.cacheDirectory,
    RnsNodeProbeFunction? probe,
    Future<String> Function(Uri)? fetch,
    Random? random,
    DateTime Function()? now,
  }) : _probe = probe ?? probeTcp,
       _fetch = fetch ?? fetchJson,
       _random = random ?? Random(),
       _now = now ?? DateTime.now;

  final Directory cacheDirectory;
  final RnsNodeProbeFunction _probe;
  final Future<String> Function(Uri) _fetch;
  final Random _random;
  final DateTime Function() _now;
  static const maxProbes = 12;
  static const concurrency = 3;
  static const cacheAge = Duration(hours: 6);
  static const cooldown = Duration(minutes: 15);
  static final endpoints = [
    Uri.parse(
      'https://directory.rns.recipes/api/directory/submitted?status=online',
    ),
    Uri.parse('https://directory.rns.recipes/api/directory/discovered'),
  ];
  File get _cache => File('${cacheDirectory.path}/public-nodes.json');
  File get _history => File('${cacheDirectory.path}/public-node-attempts.json');

  static List<RnsPublicNode> parse(String json) {
    final document = jsonDecode(json);
    if (document is! Map || document['data'] is! List) {
      throw const FormatException('Invalid node directory');
    }
    final found = <String, RnsPublicNode>{};
    for (final value in (document['data'] as List).take(5000)) {
      if (value is! Map<String, dynamic>) continue;
      final node = RnsPublicNode.fromDirectory(value);
      if (node != null) found.putIfAbsent(node.key, () => node);
    }
    return found.values.toList();
  }

  Future<List<RnsPublicNode>> _load(void Function(String) status) async {
    Map<String, dynamic>? cached;
    try {
      cached = jsonDecode(await _cache.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    final savedAt = DateTime.tryParse(cached?['savedAt']?.toString() ?? '');
    final age = savedAt == null ? null : _now().difference(savedAt);
    if (age != null && !age.isNegative && age < cacheAge) {
      try {
        return parse(jsonEncode({'data': cached!['data']}));
      } catch (_) {}
    }
    status('Loading public Reticulum nodes…');
    final rows = <dynamic>[];
    var successful = 0;
    await Future.wait(
      endpoints.map((uri) async {
        try {
          final body = await _fetch(uri);
          parse(body); // Validate schema before caching.
          rows.addAll((jsonDecode(body) as Map)['data'] as List);
          successful++;
        } catch (_) {}
      }),
    );
    if (successful == 0) {
      // A stale list can become an unrelated host: do not use it indefinitely.
      if (age != null && !age.isNegative && age < const Duration(hours: 24)) {
        status('Directory unavailable; checking recently cached nodes…');
        return parse(jsonEncode({'data': cached!['data']}));
      }
      throw StateError(
        'Public node directory is unavailable. Try again later or choose TCP manually.',
      );
    }
    final body = jsonEncode({'data': rows});
    final nodes = parse(body);
    await cacheDirectory.create(recursive: true);
    await _cache.writeAsString(
      jsonEncode({'savedAt': _now().toUtc().toIso8601String(), 'data': rows}),
      flush: true,
    );
    return nodes;
  }

  Future<List<RnsNodeProbe>> find({
    required void Function(String) onStatus,
  }) async {
    final nodes = await _load(onStatus);
    Map<String, dynamic> attempts = {};
    try {
      attempts =
          jsonDecode(await _history.readAsString()) as Map<String, dynamic>;
    } catch (_) {}
    nodes.shuffle(
      _random,
    ); // Avoid every installation hammering the first rows.
    final candidates = nodes
        .where((node) {
          final last = DateTime.tryParse(attempts[node.key]?.toString() ?? '');
          return last == null || _now().difference(last) >= cooldown;
        })
        .take(maxProbes)
        .toList();
    if (candidates.isEmpty) {
      throw StateError(
        'No new public nodes are available. Recent candidates have a 15-minute retry cooldown; you can use TCP manually.',
      );
    }
    final found = <RnsNodeProbe>[];
    var next = 0;
    var finished = 0;
    for (final candidate in candidates) {
      attempts[candidate.key] = _now().toUtc().toIso8601String();
    }
    // Bound the file and persist before connecting, including failed attempts.
    attempts.removeWhere((_, value) {
      final last = DateTime.tryParse(value.toString());
      return last == null || _now().difference(last) > const Duration(days: 1);
    });
    await cacheDirectory.create(recursive: true);
    await _history.writeAsString(jsonEncode(attempts), flush: true);
    await Future.wait(
      List.generate(concurrency, (_) async {
        while (next < candidates.length) {
          final node = candidates[next++];
          try {
            final result = await _probe(node);
            if (result != null) found.add(result);
          } catch (_) {}
          finished++;
          onStatus('Checking public nodes: $finished/${candidates.length}');
        }
      }),
    );
    found.sort((a, b) => a.latency.compareTo(b.latency));
    if (found.isEmpty) {
      throw StateError(
        'No reachable public TCP nodes were found. Check Internet access or use a manual TCP node.',
      );
    }
    return found;
  }

  static Future<String> fetchJson(Uri uri) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      return await (() async {
        final request = await client.getUrl(uri);
        request.followRedirects = false;
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final response = await request.close();
        if (response.statusCode != 200) {
          throw HttpException('Directory HTTP ${response.statusCode}');
        }
        final bytes = <int>[];
        await for (final part in response) {
          if (bytes.length + part.length > 4 * 1024 * 1024) {
            throw const FormatException('Directory response too large');
          }
          bytes.addAll(part);
        }
        return utf8.decode(bytes);
      })().timeout(const Duration(seconds: 15));
    } finally {
      client.close(force: true);
    }
  }

  static Future<RnsNodeProbe?> probeTcp(RnsPublicNode node) async {
    final addresses = await InternetAddress.lookup(
      node.host,
    ).timeout(const Duration(seconds: 3));
    final public = addresses.where(RnsPublicNode.isPublicAddress).take(2);
    for (final address in public) {
      final watch = Stopwatch()..start();
      final task = await Socket.startConnect(address, node.port);
      try {
        final socket = await task.socket.timeout(
          const Duration(seconds: 3),
          onTimeout: () {
            task.cancel();
            throw TimeoutException('TCP probe');
          },
        );
        watch.stop();
        // Avoid rapid open/close flapping on public Backbone nodes. No identity
        // or messages are transmitted by this preliminary reachability probe.
        socket.listen((_) {}, onError: (Object _) {}, cancelOnError: true);
        Timer(const Duration(seconds: 21), socket.destroy);
        return RnsNodeProbe(node, address, watch.elapsed);
      } catch (_) {
        task.cancel();
      }
    }
    return null;
  }
}

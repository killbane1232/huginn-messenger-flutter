import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import '../models/rns_public_node.dart';
import 'rns_search_cancellation.dart';

typedef RnsNodeProbeFunction = Future<RnsNodeProbe?> Function(RnsPublicNode);

class RnsNodeDirectory {
  RnsNodeDirectory({
    required this.cacheDirectory,
    this.text,
    this._probe,
    this._fetch,
    Random? random,
    DateTime Function()? now,
  }) : _random = random ?? Random(),
       _now = now ?? DateTime.now;

  final String Function(String, String)? text;
  String _t(String en, String ru) => text?.call(en, ru) ?? en;

  final Directory cacheDirectory;
  final RnsNodeProbeFunction? _probe;
  final Future<String> Function(Uri)? _fetch;
  final Random _random;
  final DateTime Function() _now;
  static const batchSize = 12;
  static const concurrency = 3;
  static const cacheAge = Duration(hours: 6);
  static final endpoints = [
    Uri.parse(
      'https://directory.rns.recipes/api/directory/submitted?status=online',
    ),
    Uri.parse('https://directory.rns.recipes/api/directory/discovered'),
  ];
  File get _cache => File('${cacheDirectory.path}/public-nodes.json');

  static List<RnsPublicNode> parse(String json) {
    final document = jsonDecode(json);
    if (document is! Map || document['data'] is! List) {
      throw const FormatException('Invalid node directory');
    }
    final found = <String, RnsPublicNode>{};
    for (final value in document['data'] as List) {
      if (value is! Map<String, dynamic>) continue;
      final node = RnsPublicNode.fromDirectory(value);
      if (node != null) found.putIfAbsent(node.key, () => node);
    }
    return found.values.toList();
  }

  Future<List<RnsPublicNode>> _load(
    void Function(String) status,
    RnsSearchCancellation cancellation,
  ) async {
    cancellation.check();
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
    status(
      _t(
        'Loading public Reticulum nodes…',
        'Загрузка публичных узлов Reticulum…',
      ),
    );
    final rows = <dynamic>[];
    var successful = 0;
    await Future.wait(
      endpoints.map((uri) async {
        try {
          final body = await (_fetch == null
              ? fetchJson(uri, cancellation: cancellation)
              : cancellation.wait(_fetch(uri)));
          parse(body); // Validate schema before caching.
          rows.addAll((jsonDecode(body) as Map)['data'] as List);
          successful++;
        } catch (_) {}
      }),
    );
    cancellation.check();
    if (successful == 0) {
      // A stale list can become an unrelated host: do not use it indefinitely.
      if (age != null && !age.isNegative && age < const Duration(hours: 24)) {
        status(
          _t(
            'Directory unavailable; checking recently cached nodes…',
            'Каталог недоступен. Проверяем недавний список узлов…',
          ),
        );
        return parse(jsonEncode({'data': cached!['data']}));
      }
      throw StateError(
        _t(
          'Public node directory is unavailable. Try again later or choose TCP manually.',
          'Каталог публичных узлов недоступен. Повторите попытку позже или настройте TCP вручную.',
        ),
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

  /// Measure the entire candidate set before any RNS route is attempted.
  /// Different names resolving to the same endpoint share one ranked entry.
  Future<RnsNodeRanking> rank({
    required void Function(String) onStatus,
    RnsSearchCancellation? cancellation,
    List<RnsPublicNode> additionalNodes = const [],
  }) async {
    final control = cancellation ?? RnsSearchCancellation();
    final endpoints = <String, RnsNodeProbe>{};
    var total = 0;
    await for (final batch in scan(
      onStatus: onStatus,
      cancellation: control,
      additionalNodes: additionalNodes,
    )) {
      total = batch.total;
      for (final result in batch.nodes) {
        final key = '${result.address.address}:${result.node.port}';
        final previous = endpoints[key];
        if (previous == null || compareProbes(result, previous) < 0) {
          endpoints[key] = result;
        }
      }
    }
    control.check();
    final ranked = endpoints.values.toList()..sort(compareProbes);
    onStatus(
      _t(
        'TCP scan complete: ${ranked.length} reachable endpoints from $total nodes.',
        'Проверка TCP завершена. Доступно адресов ${ranked.length} из $total узлов.',
      ),
    );
    return RnsNodeRanking(ranked, total);
  }

  static int compareProbes(RnsNodeProbe a, RnsNodeProbe b) {
    final latency = a.latency.compareTo(b.latency);
    return latency != 0 ? latency : a.node.key.compareTo(b.node.key);
  }

  /// Batches bound open sockets during measurement, not the ranking scope.
  Stream<RnsNodeBatch> scan({
    required void Function(String) onStatus,
    RnsSearchCancellation? cancellation,
    List<RnsPublicNode> additionalNodes = const [],
  }) async* {
    final control = cancellation ?? RnsSearchCancellation();
    List<RnsPublicNode> listed;
    try {
      listed = await _load(onStatus, control);
    } on RnsSearchCancelled {
      rethrow;
    } catch (_) {
      if (additionalNodes.isEmpty) rethrow;
      control.check();
      onStatus(
        _t(
          'Directory unavailable; measuring the saved public node…',
          'Каталог недоступен. Проверяем сохранённый узел…',
        ),
      );
      listed = [];
    }
    control.check();
    final unique = {for (final node in listed) node.key: node};
    for (final node in additionalNodes) {
      unique.putIfAbsent(node.key, () => node);
    }
    final nodes = unique.values.toList();
    if (nodes.isEmpty) {
      throw StateError(
        _t(
          'The directory contains no suitable public TCP nodes.',
          'В каталоге нет подходящих публичных узлов TCP.',
        ),
      );
    }
    nodes.shuffle(_random);
    var finished = 0;
    var reachable = 0;
    for (var offset = 0; offset < nodes.length; offset += batchSize) {
      control.check();
      final candidates = nodes.skip(offset).take(batchSize).toList();
      final found = <RnsNodeProbe>[];
      var next = 0;
      await Future.wait(
        List.generate(concurrency, (_) async {
          while (next < candidates.length) {
            control.check();
            final node = candidates[next++];
            try {
              final result = await (_probe == null
                  ? probeTcp(node, cancellation: control)
                  : control.wait(_probe(node)));
              control.check();
              if (result != null) {
                found.add(result);
                reachable++;
              }
            } on RnsSearchCancelled {
              rethrow;
            } catch (_) {}
            finished++;
            onStatus(
              _t(
                '1/2 · Measuring TCP: $finished/${nodes.length} · $reachable reachable',
                '1/2 · Проверяем TCP · $finished/${nodes.length} · доступно $reachable',
              ),
            );
          }
        }),
      );
      control.check();
      yield RnsNodeBatch(found, finished, nodes.length);
      // Release the previous batch before opening more sockets. The final
      // batch can close on its timers while RNS verification starts.
      if (finished < nodes.length) {
        await control.wait(
          Future.wait([
            for (final result in found)
              if (result.released != null) result.released!,
          ]),
        );
      }
    }
  }

  static Future<String> fetchJson(
    Uri uri, {
    RnsSearchCancellation? cancellation,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final requestBody = (() async {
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
      return await (cancellation?.wait(requestBody) ?? requestBody);
    } finally {
      client.close(force: true);
    }
  }

  static Future<RnsNodeProbe?> probeTcp(
    RnsPublicNode node, {
    RnsSearchCancellation? cancellation,
  }) async {
    final control = cancellation ?? RnsSearchCancellation();
    control.check();
    final addresses = await control.wait(
      InternetAddress.lookup(node.host).timeout(const Duration(seconds: 3)),
    );
    final public = addresses.where(RnsPublicNode.isPublicAddress).take(2);
    for (final address in public) {
      control.check();
      final watch = Stopwatch()..start();
      final task = await Socket.startConnect(address, node.port);
      try {
        final socket = await control.wait(
          task.socket
              .then((socket) {
                if (control.isCancelled) {
                  socket.destroy();
                  throw const RnsSearchCancelled();
                }
                return socket;
              })
              .timeout(
                const Duration(seconds: 3),
                onTimeout: () {
                  task.cancel();
                  throw TimeoutException('TCP probe');
                },
              ),
        );
        watch.stop();
        // Avoid rapid open/close flapping on public Backbone nodes. No identity
        // or messages are transmitted by this preliminary reachability probe.
        socket.listen((_) {}, onError: (Object _) {}, cancelOnError: true);
        final released = Completer<void>();
        Timer(const Duration(seconds: 21), () {
          socket.destroy();
          released.complete();
        });
        return RnsNodeProbe(
          node,
          address,
          watch.elapsed,
          released: released.future,
        );
      } on RnsSearchCancelled {
        task.cancel();
        rethrow;
      } catch (_) {
        task.cancel();
      }
    }
    return null;
  }
}

class RnsNodeBatch {
  const RnsNodeBatch(this.nodes, this.checked, this.total);
  final List<RnsNodeProbe> nodes;
  final int checked;
  final int total;
}

class RnsNodeRanking {
  RnsNodeRanking(List<RnsNodeProbe> nodes, this.total)
    : nodes = List.unmodifiable(nodes);
  final List<RnsNodeProbe> nodes;
  final int total;
}

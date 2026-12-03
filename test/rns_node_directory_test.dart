import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:huginn_messenger/src/models/rns_public_node.dart';
import 'package:huginn_messenger/src/services/rns_node_directory.dart';
import 'package:huginn_messenger/src/services/rns_search_cancellation.dart';

Map<String, dynamic> node(String host, {int port = 4242}) => {
  'name': host,
  'host': host,
  'port': port,
  'type': 'tcp',
  'network': 'clearnet',
  'status': 'online',
  'config': 'type = TCPClientInterface',
};
String response(List<Map<String, dynamic>> rows) => jsonEncode({'data': rows});

void main() {
  test(
    'directory filters unsupported transports, protected networks and known Go exclusions',
    () {
      final tcp = node('node.example');
      final backbone = {
        ...node('backbone.example'),
        'type': 'backbone',
        'host': null,
        'address': 'backbone.example',
        'transportEnabled': true,
      };
      final rows = [
        tcp,
        tcp,
        backbone,
        {...tcp, 'host': 'hidden.onion'},
        {...tcp, 'network': 'yggdrasil'},
        {...tcp, 'status': 'offline'},
        {...tcp, 'transportEnabled': false},
        {...tcp, 'type': 'i2p'},
        {...tcp, 'networkId': 'private'},
        {...tcp, 'config': 'passphrase = secret'},
        {...tcp, 'config': 'network_name = private'},
        {...tcp, 'host': 'RMAP.WORLD.'},
        {...tcp, 'name': 'RMAP alternative'},
        {...tcp, 'transportId': '682e34edf6dd0daa867831ebc9b4e204'},
        {...tcp, 'host': 'node.example\n[interfaces]'},
        {...tcp, 'host': 'localhost'},
        {...tcp, 'host': 'router.local'},
        {...tcp, 'port': 0},
        {...tcp, 'port': 65536},
      ];
      expect(RnsNodeDirectory.parse(response(rows)).map((n) => n.host), [
        'node.example',
        'backbone.example',
      ]);
      expect(
        () => RnsNodeDirectory.parse('{"changed_schema":[]}'),
        throwsFormatException,
      );
    },
  );
  test(
    'automatic discovery rejects local and reserved addresses including DNS results',
    () {
      for (final ip in [
        '0.0.0.0',
        '127.0.0.1',
        '10.0.0.1',
        '172.31.0.1',
        '192.168.1.1',
        '169.254.169.254',
        '100.64.0.1',
        '192.0.2.1',
        '198.51.100.1',
        '203.0.113.1',
        '198.18.0.1',
        '224.0.0.1',
        '::1',
        '::ffff:127.0.0.1',
        'fc00::1',
        'fe80::1',
        'ff02::1',
        '2001:db8::1',
        '200::1',
      ]) {
        expect(
          RnsPublicNode.isPublicAddress(InternetAddress(ip)),
          isFalse,
          reason: ip,
        );
      }
      for (final ip in ['1.1.1.1', '8.8.8.8', '2606:4700:4700::1111']) {
        expect(
          RnsPublicNode.isPublicAddress(InternetAddress(ip)),
          isTrue,
          reason: ip,
        );
      }
    },
  );
  test(
    'ranks measured connections, deduplicates, bounds parallel probes and allows retry',
    () async {
      final dir = await Directory.systemTemp.createTemp('rns-directory-test-');
      addTearDown(() => dir.delete(recursive: true));
      var now = DateTime.utc(2026, 12, 3);
      var fetches = 0, probes = 0, active = 0, peak = 0;
      final rows = List.generate(
        8,
        (i) => node('node$i.example', port: 4200 + i),
      );
      final directory = RnsNodeDirectory(
        cacheDirectory: dir,
        random: Random(1),
        now: () => now,
        fetch: (_) async {
          fetches++;
          return response(rows);
        },
        probe: (n) async {
          probes++;
          active++;
          peak = max(active, peak);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          active--;
          return RnsNodeProbe(
            n,
            InternetAddress('1.1.1.1'),
            Duration(milliseconds: n.port - 4200),
          );
        },
      );
      final ranked = await collect(directory);
      expect(
        ranked.map((r) => r.latency.inMilliseconds),
        orderedEquals(List.generate(8, (i) => i)),
      );
      expect(fetches, 2);
      expect(probes, 8);
      expect(peak, lessThanOrEqualTo(3));
      expect(await collect(directory), hasLength(8));
      expect(probes, 16);
      expect(fetches, 2);
      now = now.add(const Duration(minutes: 16));
      expect(await collect(directory), hasLength(8));
      expect(fetches, 2);
    },
  );
  test('checks the entire directory beyond the old 12-node limit', () async {
    final dir = await Directory.systemTemp.createTemp('rns-sample-test-');
    addTearDown(() => dir.delete(recursive: true));
    var probes = 0;
    final directory = RnsNodeDirectory(
      cacheDirectory: dir,
      fetch: (_) async =>
          response(List.generate(100, (i) => node('node$i.example'))),
      probe: (_) async {
        probes++;
        return null;
      },
    );
    expect(await collect(directory), isEmpty);
    expect(probes, 100);
  });
  test('cancelling the scan after a batch stops further TCP work', () async {
    final dir = await Directory.systemTemp.createTemp('rns-batch-stop-');
    addTearDown(() => dir.delete(recursive: true));
    var probes = 0;
    final directory = RnsNodeDirectory(
      cacheDirectory: dir,
      fetch: (_) async =>
          response(List.generate(40, (i) => node('node$i.example'))),
      probe: (n) async {
        probes++;
        return RnsNodeProbe(n, InternetAddress('1.1.1.1'), Duration.zero);
      },
    );
    final first = await directory.scan(onStatus: (_) {}).first;
    expect(first.total, 40);
    expect(first.checked, RnsNodeDirectory.batchSize);
    expect(probes, RnsNodeDirectory.batchSize);
  });
  test(
    'cancellation interrupts pending probes and starts no more work',
    () async {
      final dir = await Directory.systemTemp.createTemp('rns-cancel-probe-');
      addTearDown(() => dir.delete(recursive: true));
      final cancellation = RnsSearchCancellation();
      final started = Completer<void>();
      final release = Completer<void>();
      var probes = 0;
      final directory = RnsNodeDirectory(
        cacheDirectory: dir,
        fetch: (_) async =>
            response(List.generate(40, (i) => node('node$i.example'))),
        probe: (_) async {
          probes++;
          if (probes == RnsNodeDirectory.concurrency) started.complete();
          await release.future;
          return null;
        },
      );
      final result = expectLater(
        directory.scan(onStatus: (_) {}, cancellation: cancellation).toList(),
        throwsA(isA<RnsSearchCancelled>()),
      );
      await started.future;
      cancellation.cancel();
      await result.timeout(const Duration(seconds: 1));
      expect(probes, RnsNodeDirectory.concurrency);
      release.complete();
    },
  );
  test('next batch waits for previous probe sockets to be released', () async {
    final dir = await Directory.systemTemp.createTemp('rns-probe-release-');
    addTearDown(() => dir.delete(recursive: true));
    final released = Completer<void>();
    var probes = 0;
    final directory = RnsNodeDirectory(
      cacheDirectory: dir,
      fetch: (_) async =>
          response(List.generate(13, (i) => node('node$i.example'))),
      probe: (n) async {
        probes++;
        return RnsNodeProbe(
          n,
          InternetAddress('1.1.1.1'),
          Duration.zero,
          released: released.future,
        );
      },
    );
    final first = Completer<void>();
    final done = directory.scan(onStatus: (_) {}).forEach((batch) {
      if (!first.isCompleted) first.complete();
    });
    await first.future;
    await Future<void>.delayed(Duration.zero);
    expect(probes, 12);
    released.complete();
    await done;
    expect(probes, 13);
  });
  test(
    'global ranking puts a fast late-batch node first and excludes unreachable nodes',
    () async {
      final dir = await Directory.systemTemp.createTemp('rns-global-rank-');
      addTearDown(() => dir.delete(recursive: true));
      final completed = <String>[];
      final reachable = <String>[];
      final directory = RnsNodeDirectory(
        cacheDirectory: dir,
        random: Random(1),
        fetch: (_) async =>
            response(List.generate(30, (i) => node('8.8.4.${i + 1}'))),
        probe: (n) async {
          completed.add(n.host);
          if (completed.length % 7 == 0) return null;
          reachable.add(n.host);
          return RnsNodeProbe(
            n,
            InternetAddress(n.host),
            Duration(milliseconds: 1000 - completed.length),
          );
        },
      );
      final result = await directory.rank(onStatus: (_) {});
      expect(completed, hasLength(30));
      expect(result.total, 30);
      expect(
        result.nodes.map((r) => r.node.host),
        orderedEquals(reachable.reversed),
      );
      expect(result.nodes.first.node.host, completed.last);
    },
  );
  test(
    'DNS aliases are ranked once per endpoint using the fastest measurement',
    () async {
      final dir = await Directory.systemTemp.createTemp('rns-alias-rank-');
      addTearDown(() => dir.delete(recursive: true));
      final directory = RnsNodeDirectory(
        cacheDirectory: dir,
        fetch: (_) async => response([
          node('slow.example'),
          node('fast.example'),
          node('other.example'),
        ]),
        probe: (n) async => RnsNodeProbe(
          n,
          InternetAddress(n.host == 'other.example' ? '8.8.8.8' : '1.1.1.1'),
          Duration(
            milliseconds: n.host == 'slow.example'
                ? 100
                : n.host == 'fast.example'
                ? 10
                : 50,
          ),
        ),
      );
      final result = await directory.rank(onStatus: (_) {});
      expect(result.total, 3);
      expect(result.nodes.map((r) => r.node.host), [
        'fast.example',
        'other.example',
      ]);
    },
  );
  test(
    'short directory outage uses recent cache; expired cache fails explicitly',
    () async {
      final dir = await Directory.systemTemp.createTemp('rns-cache-test-');
      addTearDown(() => dir.delete(recursive: true));
      var now = DateTime.utc(2026, 12, 3);
      var offline = false;
      final directory = RnsNodeDirectory(
        cacheDirectory: dir,
        now: () => now,
        fetch: (_) async {
          if (offline) throw const SocketException('offline');
          return response([node('node.example')]);
        },
        probe: (n) async => RnsNodeProbe(
          n,
          InternetAddress('1.1.1.1'),
          const Duration(milliseconds: 10),
        ),
      );
      expect(await collect(directory), hasLength(1));
      offline = true;
      now = now.add(const Duration(hours: 7));
      expect(await collect(directory), hasLength(1));
      now = now.add(const Duration(hours: 18));
      await expectLater(collect(directory), throwsStateError);
    },
  );
}

Future<List<RnsNodeProbe>> collect(RnsNodeDirectory directory) async =>
    (await directory.rank(onStatus: (_) {})).nodes;

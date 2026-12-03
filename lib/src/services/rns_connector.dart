import 'dart:async';
import 'dart:io';
import '../models/app_event.dart';
import '../models/rns_public_node.dart';
import '../models/rns_settings.dart';
import 'messenger_service.dart';
import 'rns_node_directory.dart';
import 'rns_search_cancellation.dart';
import 'rns_settings_store.dart';

/// Selection is committed only after an authenticated RNS request to Muninn
/// succeeds. An open TCP port alone is not a successful connection.
class RnsConnector {
  RnsConnector({
    required this.store,
    required this.directory,
    required this.activate,
    required this.stop,
    RnsSearchCancellation? cancellation,
  }) : cancellation = cancellation ?? RnsSearchCancellation();
  final RnsSettingsStore store;
  final RnsNodeDirectory directory;
  final Future<bool> Function(RnsSettings settings, bool verify) activate;
  final Future<void> Function() stop;
  final RnsSearchCancellation cancellation;

  void cancel() => cancellation.cancel();

  factory RnsConnector.forService(
    MessengerService service,
    RnsSettingsStore store, {
    RnsNodeDirectory? directory,
    String? dbPath,
  }) {
    final control = RnsSearchCancellation();
    return RnsConnector(
      store: store,
      directory: directory ?? RnsNodeDirectory(cacheDirectory: store.directory),
      cancellation: control,
      stop: service.stopCore,
      activate: (settings, verify) async {
        // Never race cancellation against native initialization: shutdown must
        // wait for its handle before another core can be created.
        final ok = await service.init(
          muninnAddr: settings.address,
          muninnServers: const [],
          dbPath: dbPath,
          rnsConfig: store.configPath,
          useAutoInterface: settings.usesAuto,
        );
        if (!ok || !verify) return ok;
        control.check();
        if (service.muninnConnectionState == MuninnConnectionState.connected) {
          return true;
        }
        final connected = Completer<bool>();
        final subscription = service.events.listen((event) {
          if (event is MuninnConnectionEvent &&
              event.state == MuninnConnectionState.connected &&
              !connected.isCompleted) {
            connected.complete(true);
          }
        });
        final timer = Timer(const Duration(seconds: 60), () {
          if (!connected.isCompleted) connected.complete(false);
        });
        try {
          return await control.wait(connected.future);
        } finally {
          timer.cancel();
          await subscription.cancel();
        }
      },
    );
  }

  Future<bool> _try(
    RnsSettings settings, {
    required bool verify,
    bool restoring = false,
  }) async {
    void check() {
      if (!restoring) cancellation.check();
    }

    check();
    await stop();
    check();
    if (verify && settings.usesPublic && settings.usesAuto) {
      // LAN discovery must not make an isolated Internet node appear usable.
      final tcpOnly = RnsSettings.fromJson({
        ...settings.toJson(),
        'mode': RnsInterfaceMode.publicNode.name,
      });
      await store.writeConfig(tcpOnly);
      check();
      final verified = await activate(tcpOnly, true);
      check();
      if (!verified) return false;
      await stop();
      check();
      await store.writeConfig(settings);
      check();
      final ok = await activate(settings, false);
      check();
      return ok;
    }
    await store.writeConfig(settings);
    check();
    final ok = await activate(settings, verify);
    check();
    return ok;
  }

  Future<RnsSettings> connect(
    RnsSettings settings, {
    required void Function(String) onStatus,
  }) async {
    cancellation.check();
    final error = settings.validationError;
    if (error != null) throw FormatException(error);
    RnsSettings? previous;
    try {
      previous = await store.load();
    } catch (_) {}
    var changed = false;
    try {
      cancellation.check();
      if (!settings.usesPublic) {
        changed = true;
        if (!await _try(settings, verify: false)) {
          throw StateError('Could not start the RNS connection');
        }
        await store.saveConnection(settings);
        return settings;
      }
      final tried = <String>{};
      final savedAddress = InternetAddress.tryParse(settings.host);
      if (savedAddress != null && RnsPublicNode.isPublicAddress(savedAddress)) {
        tried.add('${savedAddress.address}:${settings.port}');
        onStatus('Checking the previously selected public node…');
        changed = true;
        try {
          if (await _try(settings, verify: true)) {
            await store.saveConnection(settings);
            return settings;
          }
        } on RnsSearchCancelled {
          rethrow;
        } catch (_) {}
        await stop();
      }
      var attempt = 0;
      var total = 0;
      var reachable = 0;
      await for (final batch in directory.scan(
        onStatus: onStatus,
        cancellation: cancellation,
      )) {
        cancellation.check();
        total = batch.total;
        reachable += batch.nodes.length;
        for (final result in batch.nodes) {
          cancellation.check();
          // DNS aliases and the previously checked saved endpoint need only
          // one RNS attempt per search.
          if (!tried.add('${result.address.address}:${result.node.port}')) {
            continue;
          }
          attempt++;
          final candidate = settings.withNode(
            host: result.address.address,
            port: result.node.port,
            name: result.node.name,
            latencyMs: result.latency.inMilliseconds,
          );
          onStatus(
            'Verifying RNS route via ${result.node.name} · candidate $attempt; TCP checked ${batch.checked}/$total…',
          );
          changed = true;
          try {
            if (await _try(candidate, verify: true)) {
              await store.saveConnection(candidate);
              onStatus(
                'Connected via ${candidate.nodeName} · TCP ${candidate.nodeLatencyMs} ms',
              );
              return candidate;
            }
          } on RnsSearchCancelled {
            rethrow;
          } catch (_) {}
          await stop();
        }
      }
      cancellation.check();
      throw StateError(
        reachable == 0
            ? 'Checked all $total suitable directory nodes: no reachable public TCP nodes. Check Internet access or use TCP manually.'
            : 'Checked all $total suitable directory nodes. No tested RNS route reached this Muninn. Check that Muninn is connected to the same wider network.',
      );
    } catch (error) {
      if (changed) {
        await stop();
        if (previous != null) {
          onStatus('Restoring the previous RNS connection…');
          try {
            if (!await _try(previous, verify: false, restoring: true)) {
              throw StateError('Could not restart the previous connection');
            }
          } catch (_) {
            throw StateError(
              '$error Previous settings are saved, but their connection could not restart.',
            );
          }
        } else {
          final file = File(store.configPath);
          if (await file.exists()) await file.delete();
        }
      }
      rethrow;
    }
  }
}

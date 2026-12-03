import 'dart:async';
import 'dart:io';
import '../models/app_event.dart';
import '../models/rns_public_node.dart';
import '../models/rns_settings.dart';
import 'messenger_service.dart';
import 'rns_node_directory.dart';
import 'rns_settings_store.dart';

/// Selection is committed only after an authenticated RNS request to Muninn
/// succeeds. An open TCP port alone is not a successful connection.
class RnsConnector {
  RnsConnector({
    required this.store,
    required this.directory,
    required this.activate,
    required this.stop,
  });
  final RnsSettingsStore store;
  final RnsNodeDirectory directory;
  final Future<bool> Function(RnsSettings settings, bool verify) activate;
  final Future<void> Function() stop;
  static const maxRouteAttempts = 3;

  factory RnsConnector.forService(
    MessengerService service,
    RnsSettingsStore store, {
    RnsNodeDirectory? directory,
    String? dbPath,
  }) => RnsConnector(
    store: store,
    directory: directory ?? RnsNodeDirectory(cacheDirectory: store.directory),
    stop: service.stopCore,
    activate: (settings, verify) async {
      final ok = await service.init(
        muninnAddr: settings.address,
        muninnServers: const [],
        dbPath: dbPath,
        rnsConfig: store.configPath,
        useAutoInterface: settings.usesAuto,
      );
      if (!ok || !verify) return ok;
      if (service.muninnConnectionState == MuninnConnectionState.connected) {
        return true;
      }
      try {
        await service.events
            .firstWhere(
              (event) =>
                  event is MuninnConnectionEvent &&
                  event.state == MuninnConnectionState.connected,
            )
            .timeout(const Duration(seconds: 60));
        return true;
      } on TimeoutException {
        return false;
      }
    },
  );

  Future<bool> _try(RnsSettings settings, {required bool verify}) async {
    await stop();
    if (verify && settings.usesPublic && settings.usesAuto) {
      // LAN discovery must not make an isolated Internet node appear usable.
      final tcpOnly = RnsSettings.fromJson({
        ...settings.toJson(),
        'mode': RnsInterfaceMode.publicNode.name,
      });
      await store.writeConfig(tcpOnly);
      if (!await activate(tcpOnly, true)) return false;
      await stop();
      await store.writeConfig(settings);
      return activate(settings, false);
    }
    await store.writeConfig(settings);
    return activate(settings, verify);
  }

  Future<RnsSettings> connect(
    RnsSettings settings, {
    required void Function(String) onStatus,
  }) async {
    final error = settings.validationError;
    if (error != null) throw FormatException(error);
    RnsSettings? previous;
    try {
      previous = await store.load();
    } catch (_) {}
    var changed = false;
    try {
      if (!settings.usesPublic) {
        changed = true;
        if (!await _try(settings, verify: false)) {
          throw StateError('Could not start the RNS connection');
        }
        await store.saveConnection(settings);
        return settings;
      }
      // A known working endpoint avoids scanning the directory on each restart.
      final savedAddress = InternetAddress.tryParse(settings.host);
      if (savedAddress != null && RnsPublicNode.isPublicAddress(savedAddress)) {
        onStatus('Checking the previously selected public node…');
        changed = true;
        try {
          if (await _try(settings, verify: true)) {
            await store.saveConnection(settings);
            return settings;
          }
        } catch (_) {}
        await stop();
      }
      final ranked = await directory.find(onStatus: onStatus);
      var attempt = 0;
      for (final result in ranked.take(maxRouteAttempts)) {
        attempt++;
        final candidate = settings.withNode(
          host: result.address.address,
          port: result.node.port,
          name: result.node.name,
          latencyMs: result.latency.inMilliseconds,
        );
        onStatus(
          'Verifying RNS route to Muninn via ${result.node.name} ($attempt/${ranked.length.clamp(1, maxRouteAttempts)})…',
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
        } catch (_) {}
        await stop();
      }
      throw StateError(
        'Public TCP nodes are reachable, but none of the tested nodes reached this Muninn over RNS. Check that Muninn is connected to the same wider network.',
      );
    } catch (error) {
      if (changed) {
        await stop();
        if (previous != null) {
          onStatus('Restoring the previous RNS connection…');
          try {
            if (!await _try(previous, verify: false)) {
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

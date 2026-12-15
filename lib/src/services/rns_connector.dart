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
    this.text,
    required this.directory,
    required this.activate,
    required this.stop,
    this.runExclusive,
    RnsSearchCancellation? cancellation,
  }) : cancellation = cancellation ?? RnsSearchCancellation();
  final String Function(String, String)? text;
  String _t(String en, String ru) => text?.call(en, ru) ?? en;

  final RnsSettingsStore store;
  final RnsNodeDirectory directory;
  final Future<bool> Function(RnsSettings settings, bool verify) activate;
  final Future<void> Function() stop;
  final Future<RnsSettings> Function(Future<RnsSettings> Function())?
  runExclusive;
  final RnsSearchCancellation cancellation;

  void cancel() => cancellation.cancel();

  /// Use the committed settings instead of any unverified node left in the
  /// native config after an interrupted search. Never consult a public directory.
  static Future<bool> resumeSaved(
    MessengerService service,
    RnsSettingsStore store,
    RnsSettings saved,
  ) async {
    await store.writeConfig(saved);
    return service.initFromStore(store, saved);
  }

  factory RnsConnector.forService(
    MessengerService service,
    RnsSettingsStore store, {
    RnsNodeDirectory? directory,
    String? dbPath,
  }) {
    final control = RnsSearchCancellation();
    return RnsConnector(
      store: store,
      text: service.appearanceSettings.text,
      directory:
          directory ??
          RnsNodeDirectory(
            cacheDirectory: store.directory,
            text: service.appearanceSettings.text,
          ),
      cancellation: control,
      stop: service.stopCore,
      runExclusive: service.runConnectionChange,
      activate: (settings, verify) async {
        // Never race cancellation against native initialization: shutdown must
        // wait for its handle before another core can be created.
        final ok = await service.initFromStore(store, settings, dbPath: dbPath);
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
  }) {
    final run = runExclusive;
    return run == null
        ? _connect(settings, onStatus: onStatus)
        : run(() => _connect(settings, onStatus: onStatus));
  }

  Future<RnsSettings> _connect(
    RnsSettings settings, {
    required void Function(String) onStatus,
  }) async {
    cancellation.check();
    final error = settings.localizedValidationError(_t);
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
          throw StateError(
            _t(
              'Could not start the RNS connection',
              'Не удалось установить соединение RNS',
            ),
          );
        }
        await store.saveConnection(settings);
        return settings;
      }
      final savedAddress = InternetAddress.tryParse(settings.host);
      final savedNode =
          savedAddress != null && RnsPublicNode.isPublicAddress(savedAddress)
          ? RnsPublicNode(
              name: settings.nodeName.isEmpty
                  ? settings.host
                  : settings.nodeName,
              host: savedAddress.address,
              port: settings.port,
            )
          : null;
      final ranked = await directory.rank(
        onStatus: onStatus,
        cancellation: cancellation,
        additionalNodes: [?savedNode],
      );
      cancellation.check();
      var attempt = 0;
      for (final result in ranked.nodes) {
        cancellation.check();
        attempt++;
        final candidate = settings.withNode(
          host: result.address.address,
          port: result.node.port,
          name: result.node.name,
          latencyMs: result.latency.inMilliseconds,
        );
        onStatus(
          _t(
            '2/2 · Verifying Muninn: $attempt/${ranked.nodes.length} · ${result.node.name} · TCP ${candidate.nodeLatencyMs} ms',
            '2/2 · Проверяем Muninn · $attempt/${ranked.nodes.length} · ${result.node.name} · TCP ${candidate.nodeLatencyMs} мс',
          ),
        );
        changed = true;
        try {
          if (await _try(candidate, verify: true)) {
            await store.saveConnection(candidate);
            onStatus(
              _t(
                'Connected via ${candidate.nodeName} · TCP ${candidate.nodeLatencyMs} ms',
                'Подключено через ${candidate.nodeName} · TCP ${candidate.nodeLatencyMs} мс',
              ),
            );
            return candidate;
          }
        } on RnsSearchCancelled {
          rethrow;
        } catch (_) {}
        await stop();
      }
      cancellation.check();
      throw StateError(
        ranked.nodes.isEmpty
            ? _t(
                'Checked all ${ranked.total} suitable nodes: no reachable public TCP nodes. Check Internet access or use TCP manually.',
                'Проверено узлов ${ranked.total}. Нет доступных публичных узлов TCP. Проверьте интернет или настройте TCP вручную.',
              )
            : _t(
                'Checked all ${ranked.total} suitable nodes. No tested RNS route reached this Muninn. Check that Muninn is connected to the same wider network.',
                'Проверено узлов ${ranked.total}. Маршрут до Muninn не найден. Проверьте подключение сервера к сети RNS.',
              ),
      );
    } catch (error) {
      if (changed) {
        await stop();
        if (previous != null) {
          onStatus(
            _t(
              'Restoring the previous RNS connection…',
              'Восстанавливаем предыдущее подключение RNS…',
            ),
          );
          try {
            if (!await _try(previous, verify: false, restoring: true)) {
              throw StateError(
                _t(
                  'Could not restart the previous connection',
                  'Не удалось восстановить предыдущее подключение',
                ),
              );
            }
          } catch (_) {
            throw StateError(
              _t(
                '$error Previous settings are saved, but their connection could not restart.',
                'Предыдущие настройки сохранены, но восстановить подключение не удалось.',
              ),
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

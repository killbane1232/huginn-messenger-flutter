import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import '../models/rns_settings.dart';
import '../services/rns_search_cancellation.dart';

class RnsSetupScreen extends StatefulWidget {
  const RnsSetupScreen({
    super.key,
    this.initial,
    this.initialError,
    required this.onConnect,
    this.progress,
    this.onCancel,
  });
  final ValueListenable<String>? progress;
  final VoidCallback? onCancel;
  final RnsSettings? initial;
  final String? initialError;
  final Future<void> Function(RnsSettings) onConnect;

  @override
  State<RnsSetupScreen> createState() => _RnsSetupScreenState();
}

class _RnsSetupScreenState extends State<RnsSetupScreen> {
  late final _destination = TextEditingController(
    text: widget.initial?.address ?? 'rns://',
  );
  late final _host = TextEditingController(text: widget.initial?.host ?? '');
  late final _port = TextEditingController(
    text: '${widget.initial?.port ?? 4242}',
  );
  late String? _error = widget.initialError;
  bool _busy = false;
  bool _cancelling = false;
  late RnsInterfaceMode _mode = widget.initial?.mode ?? RnsInterfaceMode.auto;

  @override
  void dispose() {
    _destination.dispose();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final settings = RnsSettings(
      mode: _mode,
      destination: _destination.text.trim(),
      host: _mode.usesPublic
          ? (_mode == widget.initial?.mode ? widget.initial!.host : '')
          : _host.text.trim(),
      nodeName: _mode == widget.initial?.mode
          ? widget.initial?.nodeName ?? ''
          : '',
      nodeLatencyMs: _mode == widget.initial?.mode
          ? widget.initial?.nodeLatencyMs
          : null,
      port: int.tryParse(_port.text.trim()) ?? 0,
    );
    setState(() => _error = settings.validationError);
    if (_error != null) return;
    setState(() => _busy = true);
    try {
      await widget.onConnect(settings);
    } on RnsSearchCancelled {
      if (mounted) setState(() => _error = 'Connection search cancelled.');
    } catch (error) {
      if (mounted) {
        setState(
          () => _error =
              'Connection failed. Check the RNS destination and selected network connection, then retry.\n$error',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _cancelling = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('Huginn Messenger')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(24),
            children: [
              Text(
                'Connect to Reticulum',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              const Text(
                'Enter the RNS destination of Muninn and choose how to join Reticulum.',
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _destination,
                enabled: !_busy,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Muninn destination',
                  hintText: 'rns://0123456789abcdef0123456789abcdef',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<RnsInterfaceMode>(
                initialValue: _mode,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Connection',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final mode in RnsInterfaceMode.values)
                    DropdownMenuItem(value: mode, child: Text(mode.label)),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _mode = value!;
                        _error = null;
                      }),
              ),
              if (_mode.usesAuto) ...[
                const SizedBox(height: 12),
                const Text(
                  'Discovers Reticulum nodes on the same Wi-Fi or Ethernet network. No IP address is needed. Allow local network access when prompted.',
                ),
                const SizedBox(height: 8),
                const Text(
                  'If Muninn also runs on this computer with AutoInterface, use TCP in this app and AutoInterface on the other device.',
                ),
              ],
              if (_mode.usesPublic) ...[
                const SizedBox(height: 12),
                const Text(
                  'Measures TCP connection time for all suitable nodes from directory.rns.recipes, then checks Muninn through reachable nodes from fastest to slowest.',
                ),
                const SizedBox(height: 8),
                const Text(
                  'Muninn must also be reachable in the wider RNS network. A public node does not replace your Muninn server.',
                ),
                if (widget.initial?.usesPublic == true &&
                    widget.initial!.host.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Last selected: ${widget.initial!.nodeName} · ${widget.initial!.host}:${widget.initial!.port}',
                    ),
                  ),
              ],
              if (_mode.usesTcp && !_mode.usesPublic) ...[
                const SizedBox(height: 16),
                TextField(
                  controller: _host,
                  enabled: !_busy,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'TCP node host',
                    hintText: '192.168.1.10',
                    helperText:
                        'On Android, use the Mac’s LAN IP. Emulator: 10.0.2.2.',
                    helperMaxLines: 2,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _port,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'TCP node port',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: _busy ? null : _connect,
                child: Text(_busy ? 'Connecting…' : 'Connect'),
              ),
              if (_busy) ...[
                if (widget.onCancel != null)
                  TextButton(
                    onPressed: _cancelling
                        ? null
                        : () {
                            setState(() => _cancelling = true);
                            widget.onCancel!();
                          },
                    child: Text(_cancelling ? 'Cancelling…' : 'Cancel search'),
                  ),
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                if (widget.progress != null)
                  ValueListenableBuilder<String>(
                    valueListenable: widget.progress!,
                    builder: (_, value, _) => Text(value),
                  )
                else
                  Text(
                    _mode.usesPublic
                        ? 'Checks every suitable public node until Muninn is reached. You can cancel the search.'
                        : 'Discovering the route can take up to a minute.',
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

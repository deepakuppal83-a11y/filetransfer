// Flutter 3.50 deprecates this import in favour of material_ui; it still works.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_controller.dart';
import 'models.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const TransferApp());
}

class TransferApp extends StatelessWidget {
  const TransferApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Lossless Transfer',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      darkTheme: ThemeData(
          colorSchemeSeed: Colors.indigo, brightness: Brightness.dark),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final controller = AppController();
  final targetField = TextEditingController();
  final pinField = TextEditingController();

  @override
  void initState() {
    super.initState();
    controller.onMessage = (message) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    };
    controller.init().then((_) {
      if (!mounted) return;
      targetField.text = controller.targetIp;
      pinField.text = controller.pin;
    });
  }

  @override
  void dispose() {
    targetField.dispose();
    pinField.dispose();
    controller.dispose();
    super.dispose();
  }

  Future<void> _findReceivers() async {
    final found = await controller.discover();
    if (!mounted) return;
    if (found.isEmpty) {
      controller.onMessage?.call('No receiver found. Type its IP instead.');
      return;
    }
    final ip = await showDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Receivers'),
        children: [
          for (final entry in found.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, entry.key),
              child: Text('${entry.value}  (${entry.key})'),
            ),
        ],
      ),
    );
    if (ip == null || !mounted) return;
    targetField.text = ip;
    controller.setTarget(ip);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Lossless Transfer')),
      body: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.all(12),
              children: [
                _section('This device', _deviceInfo()),
                _section('Receive', _receive()),
                _section('Send', _send()),
                _section('Transfers', _history()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _section(String title, List<Widget> children) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(title, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              ...children,
            ],
          ),
        ),
      );

  List<Widget> _deviceInfo() {
    final addresses = controller.addresses;
    if (addresses.isEmpty) {
      return [const Text('No network. Connect Wi-Fi, hotspot or USB.')];
    }
    return [
      for (var i = 0; i < addresses.length; i++)
        Row(
          children: [
            Expanded(
              child: SelectableText(
                addresses[i].ip,
                // The first entry has the highest priority.
                style: i == 0
                    ? Theme.of(context).textTheme.headlineMedium
                    : Theme.of(context).textTheme.bodyLarge,
              ),
            ),
            Tooltip(
              message: addresses[i].interfaceName,
              child: Chip(label: Text(addresses[i].type.label)),
            ),
          ],
        ),
    ];
  }

  List<Widget> _receive() => [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder),
          title: const Text('Destination folder'),
          subtitle: Text(controller.saveDirectory ?? 'Not chosen'),
          trailing: TextButton(
            onPressed: controller.pickFolder,
            child: const Text('Change'),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Receiver'),
          subtitle: Text(controller.server.isRunning
              ? 'Listening on port ${controller.server.boundPort}'
              : 'Stopped'),
          value: controller.server.isRunning,
          onChanged: controller.toggleReceiver,
        ),
      ];

  List<Widget> _send() => [
        TextField(
          controller: targetField,
          onChanged: controller.setTarget,
          decoration: InputDecoration(
            labelText: 'Target IP (e.g. 192.168.43.1 or 127.0.0.1)',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(
              tooltip: 'Find receivers',
              icon: controller.isDiscovering
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.search),
              onPressed: controller.isDiscovering ? null : _findReceivers,
            ),
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          controller: pinField,
          onChanged: controller.setPin,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'PIN (optional, same on both devices)',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: controller.isSending ? null : controller.sendFiles,
          icon: const Icon(Icons.send),
          label: Text(
              controller.isSending ? 'Sending…' : 'Send Files / Photos'),
        ),
      ];

  List<Widget> _history() {
    if (controller.records.isEmpty) return [const Text('Nothing yet.')];
    return [
      for (final record in controller.records) _recordTile(record),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: controller.clearHistory,
          child: const Text('Clear finished'),
        ),
      ),
    ];
  }

  Widget _recordTile(TransferRecord r) {
    final colors = Theme.of(context).colorScheme;
    final status = switch (r.status) {
      TransferStatus.hashing => 'Computing SHA-256',
      TransferStatus.transferring => 'Transferring',
      TransferStatus.verifying => 'Verifying',
      TransferStatus.verified => 'Verified Lossless ✓',
      TransferStatus.failed => 'Failed: ${r.error}',
    };
    final speed = '${(r.bytesPerSecond / 1000000).toStringAsFixed(1)} MB/s';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(r.direction == Direction.sent
          ? Icons.upload
          : Icons.download),
      title: Text(r.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (r.isActive) LinearProgressIndicator(value: r.progress),
          Text(r.isActive
              ? '${_size(r.bytes)} of ${_size(r.size)} · $speed'
              : '${_size(r.size)} · $speed'),
          Text(
            status,
            style: TextStyle(
              color: r.status == TransferStatus.failed
                  ? colors.error
                  : colors.primary,
            ),
          ),
          if (r.sha256 != null)
            SelectableText(
              'SHA-256 ${r.sha256}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
        ],
      ),
    );
  }

  String _size(int bytes) {
    if (bytes < 1000) return '$bytes B';
    if (bytes < 1000000) return '${(bytes / 1000).toStringAsFixed(1)} KB';
    if (bytes < 1000000000) {
      return '${(bytes / 1000000).toStringAsFixed(1)} MB';
    }
    return '${(bytes / 1000000000).toStringAsFixed(2)} GB';
  }
}

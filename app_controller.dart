import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';
import 'network.dart';
import 'transfer_client.dart';
import 'transfer_server.dart';

/// All app state and actions. The UI only reads fields and calls methods.
class AppController extends ChangeNotifier {
  AppController() {
    server = TransferServer(
      saveDirectory: () => saveDirectory,
      pin: () => pin,
      onRecord: _addRecord,
      onUpdate: _progressTick,
    );
  }

  static const _folderKey = 'save_directory';
  static const _targetKey = 'target_ip';
  static const _pinKey = 'pin';

  late final TransferServer server;
  final _client = TransferClient();
  final _scanner = NetworkScanner();
  final _discovery = Discovery();

  SharedPreferences? _prefs;
  Timer? _refreshTimer;
  Timer? _tickTimer;
  bool _scanning = false;

  /// Set by the UI to show snack bars.
  void Function(String message)? onMessage;

  String? saveDirectory;
  String targetIp = '';
  String pin = '';
  List<LocalAddress> addresses = [];
  final List<TransferRecord> records = [];
  bool isSending = false;
  bool isDiscovering = false;

  Future<void> init() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      saveDirectory = _prefs!.getString(_folderKey);
      targetIp = _prefs!.getString(_targetKey) ?? '';
      pin = _prefs!.getString(_pinKey) ?? '';
      if (Platform.isAndroid) {
        final status = await Permission.accessLocalNetwork.request();
        if (status.isDenied || status.isPermanentlyDenied) {
          _say('Allow local network access in Settings to transfer files');
        }
      }
    } catch (e) {
      _say('Startup problem: $e');
    }
    await refreshAddresses();
    _refreshTimer = Timer.periodic(
        const Duration(seconds: 5), (_) => refreshAddresses());
  }

  Future<void> refreshAddresses() async {
    if (_scanning) return;
    _scanning = true;
    try {
      addresses = await _scanner.scan();
      notifyListeners();
    } catch (e) {
      debugPrint('Interface scan failed: $e');
    } finally {
      _scanning = false;
    }
  }

  void setTarget(String value) {
    targetIp = value.trim();
    _prefs?.setString(_targetKey, targetIp);
  }

  void setPin(String value) {
    pin = value.trim();
    _prefs?.setString(_pinKey, pin);
  }

  Future<bool> _ensureStorageAccess() async {
    if (!Platform.isAndroid) return true;
    var status = await Permission.manageExternalStorage.request();
    // Android 10 and older report "restricted": use the classic permission.
    if (status.isRestricted) status = await Permission.storage.request();
    if (!status.isGranted) _say('Storage access is needed to save files');
    return status.isGranted;
  }

  Future<void> pickFolder() async {
    try {
      if (!await _ensureStorageAccess()) return;
      // Deprecated in favour of pickDirectory(), but that returns a
      // content:// URI on Android and dart:io needs a real path.
      // ignore: deprecated_member_use
      final path = await FilePicker.getDirectoryPath();
      if (path == null) return;

      // Prove the folder is writable before saving it.
      final probe = File(p.join(
          path, '.write-test-${DateTime.now().microsecondsSinceEpoch}'));
      await probe.writeAsString('ok');
      await probe.delete();

      saveDirectory = path;
      await _prefs?.setString(_folderKey, path);
      notifyListeners();
    } catch (e) {
      _say('That folder cannot be used. Pick one in internal storage. ($e)');
    }
  }

  Future<void> toggleReceiver(bool on) async {
    try {
      if (!on) {
        _discovery.stopResponding();
        await server.stop();
      } else {
        if (saveDirectory == null) {
          _say('Choose a destination folder first');
          return;
        }
        if (!await _ensureStorageAccess()) return;
        await server.start();
        try {
          await _discovery.startResponding(Platform.localHostname == 'localhost'
              ? 'Android device'
              : Platform.localHostname);
        } catch (e) {
          debugPrint('Discovery unavailable: $e');
        }
      }
    } on SocketException catch (e) {
      _say('Cannot open port ${server.port}: ${e.message}');
    } catch (e) {
      _say('Receiver error: $e');
    }
    notifyListeners();
  }

  Future<Map<String, String>> discover() async {
    isDiscovering = true;
    notifyListeners();
    try {
      return await _discovery.find([for (final a in addresses) a.ip]);
    } catch (e) {
      _say('Discovery failed: $e');
      return {};
    } finally {
      isDiscovering = false;
      notifyListeners();
    }
  }

  Future<void> sendFiles() async {
    if (isSending) return;
    isSending = true;
    notifyListeners();
    try {
      final base = TransferClient.parseTarget(targetIp);
      await _client.ping(base, pin);
      if (Platform.isAndroid) await Permission.accessMediaLocation.request();

      // file_picker returns the original files, with no re-encoding.
      final files = await FilePicker.pickFiles();
      for (final picked in files) {
        final record = TransferRecord(
          name: picked.name,
          size: 0,
          direction: Direction.sent,
          peer: base.host,
        );
        _addRecord(record);
        try {
          final path = picked.path;
          if (path == null) throw TransferException('File is not readable');
          await _client.send(
            file: File(path),
            base: base,
            pin: pin,
            record: record,
            onUpdate: _progressTick,
          );
        } catch (e) {
          record.fail(e);
        }
        notifyListeners();
      }
    } catch (e) {
      _say('$e');
    } finally {
      // On Android the picker makes cache copies; free that space.
      if (Platform.isAndroid) {
        try {
          await FilePicker.clearTemporaryFiles();
        } catch (_) {}
      }
      isSending = false;
      notifyListeners();
    }
  }

  void clearHistory() {
    records.removeWhere((r) => !r.isActive);
    notifyListeners();
  }

  void _addRecord(TransferRecord record) {
    records.insert(0, record);
    notifyListeners();
  }

  /// Coalesces progress updates into one rebuild per 150 ms. The trailing
  /// timer guarantees the final state is always drawn.
  void _progressTick() {
    _tickTimer ??= Timer(const Duration(milliseconds: 150), () {
      _tickTimer = null;
      notifyListeners();
    });
  }

  void _say(String message) => onMessage?.call(message);

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _tickTimer?.cancel();
    _discovery.stopResponding();
    server.stop();
    super.dispose();
  }
}

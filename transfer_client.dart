import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'file_utils.dart';
import 'models.dart';

class TransferClient {
  static const defaultPort = 8080;

  /// Accepts `192.168.1.5`, `127.0.0.1:18080` or `http://host:port`.
  static Uri parseTarget(String input) {
    var text = input.trim();
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null || uri.host.isEmpty) {
      throw TransferException('Enter a valid target IP address');
    }
    return Uri(
      scheme: 'http',
      host: uri.host,
      port: uri.hasPort ? uri.port : defaultPort,
    );
  }

  HttpClient _newClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 8)
    ..findProxy = (_) => 'DIRECT'; // Never route LAN traffic via a proxy.

  /// Fails fast with a readable reason before any large file is touched.
  Future<void> ping(Uri base, String pin) async {
    final client = _newClient();
    try {
      final request = await client.getUrl(base.replace(path: '/ping'));
      request.headers.set('x-pin', pin);
      final response =
          await request.close().timeout(const Duration(seconds: 8));
      final body = await utf8.decodeStream(response);
      if (response.statusCode != 200) throw TransferException(body);
    } on SocketException catch (e) {
      throw TransferException(
          'Cannot reach ${base.host}:${base.port} (${e.message})');
    } on TimeoutException {
      throw TransferException('${base.host}:${base.port} did not answer');
    } finally {
      client.close(force: true);
    }
  }

  /// Hashes the file, streams it, then checks the receiver's own hash.
  Future<void> send({
    required File file,
    required Uri base,
    required String pin,
    required TransferRecord record,
    required void Function() onUpdate,
  }) async {
    final length = await file.length();
    final modified = await file.lastModified();
    record.size = length;

    record.startPhase(TransferStatus.hashing);
    final hasher = Sha256Accumulator();
    await for (final chunk in file.openRead()) {
      hasher.add(chunk);
      record.advance(chunk.length);
      onUpdate();
    }
    final digest = hasher.close();
    record.sha256 = digest;

    final client = _newClient();
    var lastActivity = DateTime.now();
    var stalled = false;
    Timer? watchdog;
    try {
      final request = await client.postUrl(base.replace(path: '/upload'));
      request.headers
        ..contentType = ContentType.binary
        ..set('x-file-name', Uri.encodeComponent(record.name))
        ..set('x-sha256', digest)
        ..set('x-modified', '${modified.millisecondsSinceEpoch}')
        ..set('x-pin', pin);
      request.contentLength = length;

      watchdog = Timer.periodic(const Duration(seconds: 5), (_) {
        if (DateTime.now().difference(lastActivity).inSeconds > 60) {
          stalled = true;
          client.close(force: true);
        }
      });

      record.startPhase(TransferStatus.transferring);
      // addStream applies backpressure, so RAM use stays flat.
      await request.addStream(file.openRead().map((chunk) {
        lastActivity = DateTime.now();
        record.advance(chunk.length);
        onUpdate();
        return chunk;
      }));
      record.status = TransferStatus.verifying;
      onUpdate();

      final response = await request.close();
      final body = await utf8.decodeStream(response);
      record.stopClock();
      if (response.statusCode != 200) throw TransferException(body);

      final reply = jsonDecode(body) as Map<String, dynamic>;
      if (reply['sha256'] != digest) {
        throw TransferException('Receiver reported a different SHA-256');
      }
      record.succeed();
    } catch (error) {
      if (stalled) throw TransferException('Transfer stalled for 60 seconds');
      rethrow;
    } finally {
      watchdog?.cancel();
      client.close(force: true);
    }
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

import 'file_utils.dart';
import 'models.dart';

/// HTTP receiver.
///   GET  /ping    checks reachability, PIN and destination folder
///   POST /upload  raw file bytes in the body, metadata in headers
class TransferServer {
  TransferServer({
    required this.saveDirectory,
    required this.pin,
    required this.onRecord,
    required this.onUpdate,
    this.port = 8080,
  });

  final String? Function() saveDirectory;
  final String Function() pin;
  final void Function(TransferRecord record) onRecord;
  final void Function() onUpdate;
  final int port;

  HttpServer? _server;
  int _partCounter = 0;

  bool get isRunning => _server != null;

  /// The real port, useful when [port] is 0 in tests.
  int get boundPort => _server?.port ?? port;

  Future<void> start() async {
    _server ??= await shelf_io.serve(_handle, InternetAddress.anyIPv4, port);
  }

  /// Also aborts uploads in progress; their partial files are deleted.
  Future<void> stop() async {
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  Future<Response> _handle(Request request) async {
    final required = pin();
    if (required.isNotEmpty && request.headers['x-pin'] != required) {
      return Response(401, body: 'Wrong or missing PIN');
    }
    final directory = saveDirectory();
    if (directory == null || !Directory(directory).existsSync()) {
      return Response(409, body: 'Receiver has no valid destination folder');
    }
    if (request.method == 'GET' && request.url.path == 'ping') {
      return Response.ok('ready');
    }
    if (request.method == 'POST' && request.url.path == 'upload') {
      return _receive(request, directory);
    }
    return Response.notFound('Not found');
  }

  Future<Response> _receive(Request request, String directory) async {
    final encodedName = request.headers['x-file-name'];
    final expected = request.headers['x-sha256']?.toLowerCase();
    final size = request.contentLength;
    if (encodedName == null || expected == null || size == null) {
      return Response(400, body: 'Missing name, checksum or length');
    }
    final String name;
    try {
      name = sanitizeFileName(Uri.decodeComponent(encodedName));
    } catch (_) {
      return Response(400, body: 'Badly encoded file name');
    }

    final connection =
        request.context['shelf.io.connection_info'] as HttpConnectionInfo?;
    final record = TransferRecord(
      name: name,
      size: size,
      direction: Direction.received,
      peer: connection?.remoteAddress.address ?? '',
    )..startPhase(TransferStatus.transferring);
    onRecord(record);

    // Write to a temporary file; it only gets its real name once verified.
    final part = File(p.join(
      directory,
      '.incoming-${DateTime.now().microsecondsSinceEpoch}'
      '-${_partCounter++}.part',
    ));
    final hasher = Sha256Accumulator();
    IOSink? sink;
    try {
      sink = part.openWrite();
      sink.done.ignore(); // Errors surface through addStream/close below.
      await sink.addStream(
        request.read().timeout(const Duration(seconds: 60)).map((chunk) {
          hasher.add(chunk);
          record.advance(chunk.length);
          onUpdate();
          return chunk;
        }),
      );
      await sink.flush();
      await sink.close();
      sink = null;
      record.stopClock();

      if (record.bytes != size) {
        throw TransferException(
            'Connection lost after ${record.bytes} of $size bytes');
      }
      final actual = hasher.close();
      record.sha256 = actual;
      if (actual != expected) {
        throw TransferException('SHA-256 mismatch, file discarded');
      }

      final target = uniqueFile(directory, name);
      part.renameSync(target.path);
      _restoreModifiedTime(target, request.headers['x-modified']);

      record
        ..name = p.basename(target.path)
        ..succeed();
      onUpdate();
      return Response.ok(
        jsonEncode({'sha256': actual, 'savedAs': record.name}),
        headers: {'content-type': 'application/json'},
      );
    } catch (error) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (part.existsSync()) part.deleteSync();
      } catch (_) {}
      record.fail(error);
      onUpdate();
      return Response.internalServerError(body: '$error');
    }
  }

  /// Best effort: some Android volumes do not allow changing timestamps.
  void _restoreModifiedTime(File file, String? millis) {
    final value = int.tryParse(millis ?? '');
    if (value == null) return;
    try {
      file.setLastModifiedSync(DateTime.fromMillisecondsSinceEpoch(value));
    } catch (_) {}
  }
}

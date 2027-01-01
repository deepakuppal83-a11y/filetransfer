import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Incremental SHA-256, fed chunk by chunk so files never sit in RAM.
class Sha256Accumulator {
  final _DigestSink _output = _DigestSink();
  late final ByteConversionSink _input =
      sha256.startChunkedConversion(_output);

  void add(List<int> chunk) => _input.add(chunk);

  /// Finishes hashing and returns the lowercase hex digest. Call once.
  String close() {
    _input.close();
    return _output.value!.toString();
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Keeps the original name unless a part of it would be unsafe or illegal.
/// Strips any directory components, which blocks path traversal.
String sanitizeFileName(String raw) {
  var name = raw.split(RegExp(r'[/\\]')).last;
  name = name.replaceAll(RegExp(r'[<>:"|?*\x00-\x1F]'), '_');
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || name == '.' || name == '..') return 'file';
  final reserved = RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])(\.|$)',
    caseSensitive: false,
  );
  if (reserved.hasMatch(name)) name = '_$name';
  return name;
}

/// Returns `photo.jpg`, or `photo (1).jpg`, `photo (2).jpg` if taken.
/// Synchronous on purpose: call it immediately before renaming, so no other
/// upload on this isolate can claim the same name in between.
File uniqueFile(String directory, String name) {
  final stem = p.basenameWithoutExtension(name);
  final extension = p.extension(name);
  var candidate = p.join(directory, name);
  for (var i = 1;
      FileSystemEntity.typeSync(candidate) != FileSystemEntityType.notFound;
      i++) {
    candidate = p.join(directory, '$stem ($i)$extension');
  }
  return File(candidate);
}

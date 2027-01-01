/// Shared data types. Pure Dart, so the transfer layer can be unit tested.
library;

enum Direction { sent, received }

enum TransferStatus { hashing, transferring, verifying, verified, failed }

class TransferException implements Exception {
  TransferException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// One file in the history log, including its live progress.
class TransferRecord {
  TransferRecord({
    required this.name,
    required this.size,
    required this.direction,
    this.peer = '',
  });

  String name;
  int size;
  final Direction direction;
  final String peer;

  TransferStatus status = TransferStatus.transferring;
  int bytes = 0;
  double bytesPerSecond = 0;
  String? sha256;
  String? error;

  final Stopwatch _window = Stopwatch();
  final Stopwatch _phase = Stopwatch();
  int _windowStart = 0;

  bool get isActive =>
      status != TransferStatus.verified && status != TransferStatus.failed;

  double get progress => size == 0 ? 1 : (bytes / size).clamp(0.0, 1.0);

  /// Starts a new phase (hashing or transferring) and resets the counters.
  void startPhase(TransferStatus next) {
    status = next;
    bytes = 0;
    _windowStart = 0;
    bytesPerSecond = 0;
    _window
      ..reset()
      ..start();
    _phase
      ..reset()
      ..start();
  }

  /// Counts processed bytes and samples the speed twice a second.
  void advance(int count) {
    bytes += count;
    final ms = _window.elapsedMilliseconds;
    if (ms >= 500) {
      bytesPerSecond = (bytes - _windowStart) * 1000 / ms;
      _windowStart = bytes;
      _window.reset();
    }
  }

  /// Freezes the speed at the average of the network phase.
  void stopClock() {
    _phase.stop();
    final ms = _phase.elapsedMilliseconds;
    if (ms > 0) bytesPerSecond = bytes * 1000 / ms;
  }

  void succeed() => status = TransferStatus.verified;

  void fail(Object cause) {
    status = TransferStatus.failed;
    error = cause.toString();
  }
}

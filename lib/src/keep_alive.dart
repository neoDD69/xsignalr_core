// Keep-alive helper for HubConnection:
//  - Infinite reconnect with exponential backoff when the connection closes
//    after SignalR's built-in withAutomaticReconnect attempts are exhausted.
//  - Periodic health check that forces a reconnect if the connection is
//    observed in the disconnected state.
//  - Hook to re-register message handlers after any reconnect, because
//    handlers registered via `on(...)` are lost when the underlying
//    connection is torn down and re-established.
import 'dart:async';

import 'hub_connection.dart';

typedef KeepAliveLogger = void Function(String message);

class HubConnectionKeepAlive {
  final HubConnection connection;
  final String name;

  /// Called after every successful (re)connect so the caller can re-register
  /// its `connection.on(...)` handlers. Safe to re-register even if handlers
  /// are still attached — callers typically do OFF/ON as a pair.
  final FutureOr<void> Function()? onReconnected;

  final Duration initialRetryDelay;
  final Duration maxRetryDelay;
  final Duration healthCheckInterval;

  final KeepAliveLogger log;

  Timer? _healthCheckTimer;
  bool _retrying = false;
  bool _attached = false;

  HubConnectionKeepAlive({
    required this.connection,
    required this.name,
    this.onReconnected,
    this.initialRetryDelay = const Duration(seconds: 5),
    this.maxRetryDelay = const Duration(seconds: 60),
    this.healthCheckInterval = const Duration(seconds: 30),
    KeepAliveLogger? logger,
  }) : log = logger ?? print;

  void attach() {
    if (_attached) return;
    _attached = true;

    connection.onclose((exception) {
      log('$name disconnected: $exception');
      _retryForever();
    });
    connection.onreconnecting(
        (exception) => log('$name reconnecting: $exception'));
    connection.onreconnected((connectionId) async {
      log('$name reconnected: $connectionId');
      await _fireOnReconnected();
      log('$name handlers re-registered after auto-reconnect');
    });

    _startHealthCheck();
  }

  void detach() {
    _healthCheckTimer?.cancel();
    _healthCheckTimer = null;
    _attached = false;
  }

  void _startHealthCheck() {
    _healthCheckTimer?.cancel();
    _healthCheckTimer = Timer.periodic(healthCheckInterval, (_) {
      if (connection.state == HubConnectionState.disconnected) {
        log('HealthCheck: $name disconnected, reconnecting...');
        _retryForever();
      }
    });
  }

  Future<void> _retryForever() async {
    if (_retrying) return;
    _retrying = true;
    try {
      var delay = initialRetryDelay;
      while (connection.state != HubConnectionState.connected) {
        await Future<void>.delayed(delay);
        if (connection.state == HubConnectionState.connected) return;
        try {
          await connection.start();
          log('$name reconnected after retry');
          await _fireOnReconnected();
          log('$name handlers re-registered');
          return;
        } catch (e) {
          log('$name retry failed (next in ${delay.inSeconds}s): $e');
          final nextSec = (delay.inSeconds * 2)
              .clamp(initialRetryDelay.inSeconds, maxRetryDelay.inSeconds);
          delay = Duration(seconds: nextSec);
        }
      }
    } finally {
      _retrying = false;
    }
  }

  Future<void> _fireOnReconnected() async {
    final cb = onReconnected;
    if (cb == null) return;
    try {
      await cb();
    } catch (e) {
      log('$name onReconnected callback threw: $e');
    }
  }
}

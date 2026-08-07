import 'dart:async';

import 'hub_connection.dart';
import 'page_lifecycle_stub.dart' if (dart.library.html) 'page_lifecycle_web.dart' as page;

/// Tiene viva una [HubConnection] per tutta la vita dell'app, e soprattutto **si accorge quando
/// non e' piu' viva**.
///
/// Il problema che risolve non e' la disconnessione - quella la gestisce gia' il reconnect
/// automatico - ma la **connessione zombie**: lo stato dice `connected` e sotto non c'e' piu'
/// niente. Succede quando il socket muore in un modo che il client non vede passare: il browser
/// congela la scheda (Back-Forward Cache, freeze del Page Lifecycle), il server viene riavviato,
/// la rete cambia sotto. L'app smette di ricevere e nessuno lancia un errore.
///
/// Per questo il controllo **non guarda `state`**, che in quello scenario e' proprio il dato di cui
/// non ci si puo' fidare, ma il **round-trip**: invoca un metodo sull'hub e aspetta la risposta.
/// Va bene QUALSIASI risposta, anche l'errore "metodo inesistente": dimostra che il canale porta i
/// byte fino al server e ritorno. Solo il silenzio significa trasporto morto.
///
/// Uso tipico (lo fa gia' il Kernel in `XfxUtils.initialize_SignalR_INTERNAL`):
/// ```dart
/// final watchdog = HubConnectionWatchdog.attach(conn, name: 'DataHub', onRestored: registraHandler);
/// ```
class HubConnectionWatchdog {
  final HubConnection connection;

  /// Nome leggibile dell'hub, usato solo nei messaggi di log.
  final String name;

  /// Chiamata dopo ogni riapertura riuscita: e' il posto dove l'app ri-registra i suoi handler.
  final void Function()? onRestored;

  /// Ogni quanto si controlla la connessione.
  final Duration checkEvery;

  /// Quanto si aspetta la risposta al probe prima di dichiarare morto il trasporto.
  final Duration probeTimeout;

  /// Quanto si aspetta che una chiusura si completi prima di procedere comunque.
  final Duration stopTimeout;

  /// Metodo invocato come prova di vita. Non serve che esista sul server (vedi sopra), ma se
  /// esiste - `public Task Ping() => Task.CompletedTask;` - evita un errore nei log lato server.
  final String probeMethod;

  /// Tetto del backoff fra due tentativi di riapertura.
  final int maxBackoffSeconds;

  final void Function(String message)? _log;

  Timer? _timer;
  void Function()? _detachLifecycle;
  bool _probing = false;
  bool _reconnecting = false;
  bool _disposed = false;

  HubConnectionWatchdog._(
    this.connection, {
    required this.name,
    required this.onRestored,
    required this.checkEvery,
    required this.probeTimeout,
    required this.stopTimeout,
    required this.probeMethod,
    required this.maxBackoffSeconds,
    required void Function(String message)? log,
  }) : _log = log;

  /// Aggancia il watchdog a [connection] e lo avvia. Se la connessione e' gia' giu' quando lo si
  /// attacca (start iniziale fallito, p.es. server non ancora in piedi), la riapertura parte subito.
  static HubConnectionWatchdog attach(
    HubConnection connection, {
    String name = 'hub',
    void Function()? onRestored,
    Duration checkEvery = const Duration(seconds: 30),
    Duration probeTimeout = const Duration(seconds: 10),
    Duration stopTimeout = const Duration(seconds: 5),
    String probeMethod = 'Ping',
    int maxBackoffSeconds = 30,
    void Function(String message)? log,
  }) {
    final watchdog = HubConnectionWatchdog._(
      connection,
      name: name,
      onRestored: onRestored,
      checkEvery: checkEvery,
      probeTimeout: probeTimeout,
      stopTimeout: stopTimeout,
      probeMethod: probeMethod,
      maxBackoffSeconds: maxBackoffSeconds,
      log: log,
    );
    watchdog._start();
    return watchdog;
  }

  void _start() {
    // onclose() ACCODA un callback, non sostituisce quelli dell'app: la caduta che il client vede
    // passare fa ripartire la riapertura subito, senza aspettare il giro del controllo periodico.
    connection.onclose((exception) {
      _write('$name: caduto ($exception)');
      _reconnectForever('onclose');
    });

    _timer = Timer.periodic(checkEvery, (_) => check('periodico'));

    _detachLifecycle = page.listenPageLifecycle(
      // Risveglio: la pagina ha continuato a girare, la connessione va verificata - non buttata.
      onWakeUp: (reason) => check(reason),
      // Ripristino da congelamento: il socket e' morto per certo, si riapre senza verificare.
      onRestoredFromFreeze: (reason) => forceReconnect(reason),
    );

    if (connection.state != HubConnectionState.connected) _reconnectForever('avvio');
  }

  /// Un controllo immediato, fuori dal giro periodico.
  void check(String reason) {
    if (_disposed) return;
    final stato = connection.state;
    if (stato == HubConnectionState.disconnected) {
      _write('$name: disconnesso ($reason)');
      _reconnectForever(reason);
    } else if (stato == HubConnectionState.connected) {
      _probe(reason);
    }
    // connecting/reconnecting: sta gia' lavorando per conto suo, lasciarlo in pace.
  }

  /// La prova di vita: un round-trip vero verso l'hub.
  Future<void> _probe(String reason) async {
    if (_probing || _reconnecting || _disposed) return;
    _probing = true;
    try {
      await connection.invoke(probeMethod).timeout(probeTimeout);
    } on TimeoutException {
      _write('$name: nessuna risposta in ${probeTimeout.inSeconds}s con state=${connection.state} => connessione zombie ($reason)');
      await forceReconnect('probe muto');
    } catch (_) {
      // Risposta arrivata, anche se di errore: il canale e' vivo e non c'e' niente da fare.
    } finally {
      _probing = false;
    }
  }

  /// Chiusura e riapertura INCONDIZIONATE: si usa quando sappiamo che il trasporto e' morto ma lo
  /// stato dice altro. Senza lo stop() esplicito la riapertura non sarebbe nemmeno possibile,
  /// perche' start() e' lecito solo da 'disconnected'.
  Future<void> forceReconnect(String reason) async {
    if (_disposed || _reconnecting) return;
    _write('$name: chiudo e riapro ($reason)');
    try {
      await connection.stop().timeout(stopTimeout);
    } catch (e) {
      _write('$name: chiusura non completata ($e), procedo comunque');
    }
    await _reconnectForever(reason);
  }

  /// Riapertura con backoff esponenziale, senza mai arrendersi. Un solo giro per volta: `onclose`,
  /// controllo periodico e risveglio della pagina possono chiamarla insieme senza pestarsi i piedi.
  Future<void> _reconnectForever(String reason) async {
    if (_reconnecting || _disposed) return;
    _reconnecting = true;
    try {
      // Il primo tentativo va fatto SUBITO: partire dal delay costerebbe un buco garantito
      // ad ogni caduta, anche quando il server e' gia' tornato.
      var delaySec = 0;
      var giriNonDisconnected = 0;
      while (connection.state != HubConnectionState.connected) {
        if (delaySec > 0) await Future.delayed(Duration(seconds: delaySec));
        if (_disposed) return;
        if (connection.state == HubConnectionState.connected) return;

        // start() e' lecito solo da 'disconnected': se e' connecting/reconnecting aspetto. Ma una
        // chiusura che non completa (scheda congelata a meta') lascerebbe lo stato in
        // 'disconnecting' per sempre e questo giro non finirebbe mai: ogni 10 attese ri-sollecito
        // la chiusura, che da 'disconnecting' e' idempotente.
        if (connection.state != HubConnectionState.disconnected) {
          if (++giriNonDisconnected % 10 == 0) {
            connection.stop().catchError((e) {
              _write('$name: chiusura di sblocco fallita ($e)');
            });
          }
          await Future.delayed(const Duration(seconds: 1));
          continue;
        }
        giriNonDisconnected = 0;

        try {
          await connection.start();
          _write('$name: riaperto ($reason)');
          onRestored?.call();
          return;
        } catch (e) {
          delaySec = delaySec == 0 ? 2 : (delaySec * 2).clamp(2, maxBackoffSeconds);
          _write('$name: riapertura fallita, riprovo fra ${delaySec}s ($e)');
        }
      }
    } finally {
      _reconnecting = false;
    }
  }

  void _write(String message) => _log?.call(message);

  /// Stacca timer e ascoltatori. La connessione NON viene chiusa: e' di chi l'ha creata.
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _detachLifecycle?.call();
    _detachLifecycle = null;
  }
}

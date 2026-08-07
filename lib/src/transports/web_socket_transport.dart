
import 'dart:async';

import 'package:http/http.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../signalr_core.dart';
import 'web_socket_channel_api.dart'
    if (dart.library.html) 'web_socket_channel_html.dart'
    if (dart.library.io) 'web_socket_channel_io.dart' as platform;

class WebSocketTransport implements Transport {
  /// Quanto si aspetta che il socket si apra DAVVERO prima di dichiarare fallito il transport.
  /// Oltre questa soglia si preferisce fallire (e lasciare che il client provi SSE/long polling
  /// o ritenti) piuttosto che restare appesi a un socket che non si apre.
  static Duration openTimeout = const Duration(seconds: 15);

  final Logging? _logging;
  final AccessTokenFactory? _accessTokenFactory;
  final bool? _logMessageContent;
  final BaseClient? _client;

  StreamSubscription<dynamic>? _streamSubscription;
  WebSocketChannel? _channel;

  /// Un transport si chiude UNA volta sola: errore e chiusura del socket arrivano spesso in
  /// coppia, e senza questo flag notificherebbero due volte chi sta sopra.
  bool _closed = false;

  WebSocketTransport({
    BaseClient? client,
    AccessTokenFactory? accessTokenFactory,
    Logging? logging,
    bool? logMessageContent,
  })  : _logging = logging,
        _accessTokenFactory = accessTokenFactory,
        _logMessageContent = logMessageContent,
        _client = client {
    onreceive = null;
    onclose = null;
  }

  @override
  OnClose? onclose;

  @override
  OnReceive? onreceive;

  @override
  Future<void> connect(String? url, TransferFormat? transferFormat) async {
    assert(url != null);
    assert(transferFormat != null);

    _logging?.call(LogLevel.trace, '(WebSockets transport) Connecting.');

    if (_accessTokenFactory != null) {
      final token = await _accessTokenFactory();
      if (token != null && token.isNotEmpty) {
        final encodedToken = Uri.encodeComponent(token);
        url = '${url!}${url.contains('?') ? '&' : '?'}access_token=$encodedToken';
      }
    }

    url = url!.replaceFirst(RegExp(r'^http'), 'ws');

    _channel = await platform.connect(Uri.parse(url), client: _client!);

    // david 07/08/2026	ATTESA DELL'APERTURA: e' la riga che mancava, ed e' la radice dei
    //   "client connesso che non riceve niente". `WebSocketChannel.connect()` restituisce un canale
    //   ancora in CONNECTING; senza aspettare `ready` questo metodo dichiarava avviato il transport
    //   anche quando il socket non si sarebbe mai aperto (API riavviata, tab congelata dal browser,
    //   rete cambiata). Da li' in poi:
    //     - HttpConnection passava a 'connected' e HubConnection.state mentiva, per sempre;
    //     - l'errore di apertura restava appeso al completer di `ready`, che nessuno ascoltava:
    //       finiva in console come "Uncaught Error" e il client non ne sapeva nulla;
    //     - il fallback sugli altri transport non scattava mai, perche' nessuno falliva.
    //   Aspettandola, un socket che non si apre fa fallire connect(): _createTransport prova il
    //   transport successivo e, se cadono tutti, start() fallisce davvero. Lo stato torna onesto.
    try {
      await _channel!.ready.timeout(openTimeout);
    } catch (e) {
      _logging?.call(LogLevel.error, '(WebSockets transport) apertura fallita verso $url: ${e.toString()}');
      try {
        await _channel!.sink.close();
      } catch (_) {
        // il canale non si e' mai aperto: che la chiusura fallisca e' irrilevante
      }
      _channel = null;
      throw Exception('WebSocket non aperta verso $url: ${e.toString()}');
    }

    _logging?.call(LogLevel.information, 'WebSocket connected to $url.');

    _streamSubscription = _channel?.stream.listen(
      (data) {
        final dataDetail = getDataDetail(data, _logMessageContent);
        _logging?.call(LogLevel.trace, '(WebSockets transport) data received. $dataDetail');
        onreceive?.call(data);
      },
      onError: (error) {
        _logging?.call(LogLevel.error, '(WebSockets transport) socket error: ${error.toString()}');
        // david 07/08/2026	prima qui c'era SOLO il log: un errore sul socket (chiusura anomala,
        //   rete sparita, server che se ne va) non chiudeva il transport, quindi HttpConnection non
        //   veniva avvisata e la connessione restava "viva" senza piu' nessun canale sotto.
        _close(error is Exception ? error : Exception(error.toString()));
      },
      onDone: () {
        _close(null);
      },
    );
  }

  @override
  Future<void> send(dynamic data) async {
    if (_channel == null || _channel!.closeCode != null) {
      throw Exception('WebSocket is not in the OPEN state');
    }
    _logging?.call(
      LogLevel.trace,
      '(WebSockets transport) sending data. ${getDataDetail(data, _logMessageContent)}.',
    );
    _channel!.sink.add(data);
  }

  @override
  Future<void> stop() async {
    _close(null);
  }

  void _close(Exception? error) {
    if (_closed) return;
    _closed = true;

    _streamSubscription?.cancel();
    _channel?.sink.close();
    _channel = null;

    _logging?.call(LogLevel.trace, '(WebSockets transport) socket closed.');
    // Il giro di notifiche di chi sta sopra (HttpConnection._stopConnection) puo' lanciare - p.es.
    // se il socket muore mentre la connessione e' ancora in 'connecting'. Se lo lasciassimo
    // passare, l'eccezione uscirebbe dall'handler di uno Stream e diventerebbe un errore non
    // gestito, cioe' il sintomo che questo file esiste per evitare.
    try {
      onclose?.call(error);
    } catch (e) {
      _logging?.call(LogLevel.error, '(WebSockets transport) onclose ha lanciato: ${e.toString()}');
    }
  }
}

## 1.0.0

- Initial version, created by Stagehand

## 1.0.1

- Formatting and other updates.

## 1.0.2 

- Bug fix.

## 1.0.3 

- Fixed web socket implementation. Other bugs.

## 1.0.4

- Fixed invoke method.

## 1.0.5

- Fixed typo in negotiate response - [f28f4bf](https://github.com/jamiewest/signalr_core/commit/f28f4bfa6f174dc24b2614ece057fcaaf3d121d1) 

## 1.0.6

- Bug fixes - [359e1ae](https://github.com/dart-lang/http/commit/469ea67d412d4e90ade81bc672b601d4d663e685), [ab4a902](https://github.com/jamiewest/signalr_core/commit/ab4a9020c72c5ba1f9560940fade536516cb1292), [9cfeea4](https://github.com/jamiewest/signalr_core/commit/9cfeea4a86a78ce32f29a3147cf58532415ea814)

## 1.0.7

- Bug fixes - [51cba40](https://github.com/jamiewest/signalr_core/commit/51cba400e52640b7f2fdf0dd4154061d8117e778)

## 1.0.8

- Bug Fixes - [dc767b9](https://github.com/jamiewest/signalr_core/commit/dc767b943a5cf9dee6d464cae5c7e015c99deb50)

## 1.1.0

- Null safety contributed by Mol0ko [#44](https://github.com/jamiewest/signalr_core/commit/7e8eaaf7a7940c60385a076625b75f126a1292d7)

## 1.1.1 

- Bug fixes contributed by janjoosse [#49](https://github.com/jamiewest/signalr_core/pull/49)

## 1.1.2

- Updated packages

## 2.0.0

- **BREAKING**: il package è ora Flutter-only. Aggiunta la dipendenza da
  `flutter` e alzato l'SDK a `>=3.4.0 <4.0.0`, in linea con XFramework.
  Non è più utilizzabile da codice Dart puro (CLI, server).
- Rimossi i dev_dependencies (`lints`, `test`), `analysis_options.yaml` e
  la cartella `test/`.
- Fix: il token restituito dalla `accessTokenFactory` veniva forzato con
  `token!` pur essendo nullable, con TypeError se la factory ritornava
  `null`. Ora viene controllato prima dell'uso.

## 2.1.0

Tema unico: **la connessione zombie**, cioè lo stato che dice `connected` mentre
sotto non c'è più nessun canale. Sul web è la norma quando il browser congela la
scheda (Back-Forward Cache, freeze del Page Lifecycle), il server viene riavviato
o la rete cambia: l'app smette di ricevere e nessuno lancia un errore.

- **Fix (causa radice)**: `WebSocketTransport.connect()` non aspettava che il
  socket si aprisse davvero. `WebSocketChannel.connect()` restituisce un canale
  ancora in CONNECTING, quindi il transport dichiarava avviato anche ciò che non
  si sarebbe mai aperto: la connessione passava a `connected` e ci restava per
  sempre, il fallback sugli altri transport non scattava mai, e l'errore di
  apertura - appeso al completer di `ready` che nessuno ascoltava - finiva in
  console come "Uncaught Error" all'insaputa del client. Ora si attende `ready`
  con un timeout (`WebSocketTransport.openTimeout`, default 15s).
- **Fix**: l'`onError` dello stream del socket si limitava a loggare; un errore
  del trasporto non chiudeva più niente e non arrivava a chi stava sopra. Ora
  chiude il transport, che notifica `HttpConnection` una volta sola (chiusura
  idempotente) e senza far uscire eccezioni dall'handler dello stream.
- **Nuovo**: `HubConnectionWatchdog` - riapertura infinita con backoff, controllo
  periodico, e soprattutto un **probe di liveness** che non guarda `state` ma fa
  un round-trip vero sull'hub (`invoke`): qualsiasi risposta, anche l'errore
  "metodo inesistente", dimostra che il canale è vivo; solo il silenzio no.
- **Nuovo**: hook di ciclo di vita della pagina (import condizionale, sul web
  `visible`/`focus`/`online`/`pageshow`/`resume`). Il ritorno da un congelamento
  non viene verificato ma riaperto d'ufficio: lì il socket è morto per certo.

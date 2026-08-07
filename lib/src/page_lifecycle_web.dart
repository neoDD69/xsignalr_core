import 'dart:async';
import 'dart:html' as html;

/// Hook di ciclo di vita della PAGINA, versione browser.
///
/// Il browser sospende e uccide le WebSocket quando la pagina smette di essere in primo piano, e
/// lo fa in due modi diversi che vanno distinti:
///  - **risveglio** (`visible`, `focus`, ritorno della rete): la pagina ha continuato a girare, la
///    connessione POTREBBE essere ancora buona -> si verifica, non si butta via niente;
///  - **ripristino da congelamento** (`pageshow` con `persisted`, cioe' Back-Forward Cache, e
///    `resume` del Page Lifecycle): la pagina e' stata congelata del tutto e le sue WebSocket sono
///    state chiuse dal browser -> il socket e' morto per certo, non c'e' niente da verificare.
typedef PageLifecycleCallback = void Function(String reason);

/// `persisted` dice se il 'pageshow' e' il primo caricamento o un ritorno da bfcache. Non e'
/// tipizzata su tutte le implementazioni di dart:html in circolazione: la si legge dinamica.
bool _isPersisted(dynamic event) {
  try {
    return event.persisted == true;
  } catch (_) {
    return false;
  }
}

/// Aggancia gli eventi di risveglio della pagina. Restituisce la funzione che li stacca.
void Function() listenPageLifecycle({
  required PageLifecycleCallback onWakeUp,
  required PageLifecycleCallback onRestoredFromFreeze,
}) {
  final subs = <StreamSubscription<dynamic>>[];

  subs.add(html.document.onVisibilityChange.listen((_) {
    if (html.document.visibilityState == 'visible') onWakeUp('visible');
  }));

  // 'focus' copre il rientro da un'ALTRA APP: l'alt-tab non cambia la visibilityState del
  // documento (la pagina resta 'visible'), quindi visibilitychange non scatta.
  subs.add(html.window.onFocus.listen((_) => onWakeUp('focus')));

  subs.add(html.window.onOnline.listen((_) => onWakeUp('online')));

  subs.add(html.window.on['pageshow'].listen((event) {
    if (_isPersisted(event))
      onRestoredFromFreeze('bfcache');
    else
      onWakeUp('pageshow');
  }));

  // 'resume' e' il congelamento di Chrome SENZA navigazione (tab in background da molto tempo):
  // stessa fine per la WebSocket, ma nessun 'pageshow' ad avvisare.
  subs.add(html.document.on['resume'].listen((_) => onRestoredFromFreeze('resume')));

  return () {
    for (final s in subs) {
      s.cancel();
    }
  };
}

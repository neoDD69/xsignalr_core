/// Hook di ciclo di vita della PAGINA. Esistono solo nel browser: fuori dal web questo stub non
/// aggancia niente e il watchdog resta col suo controllo periodico, che basta.
typedef PageLifecycleCallback = void Function(String reason);

/// Aggancia gli eventi di risveglio della pagina. Restituisce la funzione che li stacca.
void Function() listenPageLifecycle({
  required PageLifecycleCallback onWakeUp,
  required PageLifecycleCallback onRestoredFromFreeze,
}) {
  return () {};
}

# Handoff: libsignal, respuesta del teclado e interoperabilidad

Actualizado: 2026-12-06. Rama de trabajo: `main`. Base: `a320a78`.

## Contrato de trabajo

- Orden obligatorio: **1. libsignal → 2. teclado → 3. iOS–Android**.
- Mantener PQXDH con preclaves Kyber firmadas. Rechazar bundles incompletos
  o inválidos; no introducir fallback clásico silencioso.
- Conservar identidades, claves, sesiones e historial. Un error de lectura
  no autoriza a borrar datos ni a crear otra identidad.
- Un commit pequeño por cambio lógico, con este handoff actualizado y las
  comprobaciones correspondientes aprobadas. No publicar releases; hacer
  push únicamente con autorización explícita.
- Separar evidencia ejecutada de análisis estático y pruebas pendientes.
- No tocar `fix16kb.md`: ya estaba sin seguimiento antes de esta tarea.

## Estado actual

**Fase 1 validada en laboratorio; fase 2 implementada y validada automáticamente,
pendiente de prueba manual; fase 3 sin implementar.**

- iOS anterior: libsignal **0.87.1**, identificado en el binario FFI.
- Android actual: `org.signal:libsignal-android:0.86.5`.
- Candidata iOS: **0.109.1**, release oficial del 2026-12-04.
- Integración validada: Swift Package fijado a esa
  versión y XCFramework oficial con checksum publicado por Signal.
- Las fuentes/bibliotecas antiguas siguen en el repositorio, excluidas de
  la compilación nueva. No se han borrado.
- Build de app y extensión en simulador: aprobado.
- Última ejecución de `SignalUpgradeTests`: **4 aprobados, 0 fallos**:
  intercambio PQXDH/recarga nueva; firma Kyber inválida; ausencia de
  privada Kyber; recarga y descifrado de un fixture generado por 0.87.1.
- Fixture antiguo integrado en tests, con claves exclusivamente
  desechables. Se comprueba también que la identidad serializada no cambia.
- Build **Release para dispositivo iOS sin firma: aprobado**. Esto es
  compilación, no ejecución en un iPhone físico.
- Los dos ejecutables Release contienen la cadena de versión libsignal
  **0.109.1** y sus Info.plist conservan mínimo **iOS 16.0**.
- Validadas la lectura comprobada de cuenta, restauración antes de activar
  E2EE y protección frente a recreación de identidad por fallos de lectura.
- Suite del último checkpoint validado: **111/111 aprobados**. Build Release
  para dispositivo sin firma repetido y aprobado. Todos los consumidores UI
  usan el propietario serial; el singleton raw se ha retirado. Pendiente
  validar la interacción física, VoiceOver y un host real.
- La actualización de dependencia y sus tests se separan de los cambios
  de protección de almacenamiento. Base de almacenamiento en `bac0802`;
  conexión de recarga aprobada tras corregir los hallazgos de revisión.

## Plan y puertas de salida

### 1. Actualizar libsignal sin pérdida de estado

- [x] Identificar versión real y revisar fuentes del tag exacto.
- [x] Fijar fuentes y FFI a 0.109.1; checksum en
  `SignalBinary/Package.swift`.
- [x] Adaptar llamadas de app y extensión a las direcciones locales
  requeridas por la nueva API.
- [x] Compilar ambos targets y probar PQXDH/firma Kyber inválida.
- [x] Probar lectura y uso de sesión serializada por **0.87.1 real**.
- [x] Revisar fallos de recarga para evitar sustitución de identidades o
  sobrescritura de estado parcialmente leído.
- [x] Comprobar build para dispositivo sin publicar ni modificar cuentas.
- [x] Revisar diff y lockfile; checkpoint de actualización validada.

**Puerta:** no iniciar implementación del teclado hasta aprobar la
regresión de sesiones antiguas y los builds. No prometer compatibilidad
total con todos los historiales a partir de un solo fixture.

### 2. Corregir sensibilidad y respuesta del teclado

- [x] Superficie táctil sin huecos ni solapamientos arbitrarios.
- [x] Seguimiento por dedo, rollover y una sola confirmación; deslizamiento
  correctivo y acentos sin caracteres duplicados.
- [x] Borrado repetido con una sola espera y cancelación al cambiar destino
  o desaparecer el teclado.
- [x] Corregir restricciones de altura y conservar controles accesibles.
- [x] Separar inserción de teclas de salida cifrada hacia el host.
- [x] Sacar carga/E2EE costosa del hilo UI con un propietario serial;
  impedir resultados tardíos sobre otro documento o borrador.
- [x] Pruebas deterministas de geometría, estado y entrega asíncrona.
- [ ] Validación manual de pulsaciones, VoiceOver y host real.

Commits previstos: superficie táctil; controles/cancelación; enrutamiento
y trabajo E2EE. Ajustar el tamaño según lo que sea comprobable por separado.

**Puerta:** builds y regresiones aprobados; comprobar pulsaciones rápidas,
dos dedos, acentos, borrar y cambio de campo. No anunciar porcentajes de
mejora sin mediciones en dispositivo.

### 3. Habilitar conversaciones iOS–Android conservando PQXDH

- [ ] Contrastar formato JSON real de ambos lados y fijar vectores comunes.
- [ ] Corregir incompatibilidades sin romper mensajes iOS existentes.
- [ ] Aceptar ID Kyber `0` como válido cuando corresponda; exigir clave y
  firma válidas, sin rama clásica por un ID cero.
- [ ] Revisar qué almacén Kyber rota/usa Android y persistencia de claves.
- [ ] Pruebas cruzadas en ambas direcciones con las bibliotecas reales:
  invitación, primer mensaje, respuesta, reinicio y rotación.
- [ ] Rechazar bundles sin Kyber, firma alterada y mensajes manipulados.

**Puerta:** pruebas cruzadas ejecutadas, no solo comparación de fuentes.
Si hiciera falta actualizar Android, documentar la razón antes del cambio.

## Hallazgos de investigación (no mediciones)

Auditoría estática del teclado:

- Huecos entre teclas/filas y ampliaciones bloqueadas por el hit-test padre.
- Inserción en `touchDown` y posterior inserción del acento: posible
  duplicación. No corregir borrando provisionalmente texto de otro dedo.
- Inicialización y operaciones E2EE síncronas en el hilo principal.
- La salida cifrada puede volver al campo secreto y borrarse en lugar de
  insertarse en el host.
- Altura impuesta 216 pt frente a contenido de 210 pt.

Auditoría estática del protocolo, todavía pendiente de verificación propia:

- Android parece usar JSON posicional y Swift objetos.
- iOS publica inicialmente ID Kyber `0`; Android parece desviarlo a una
  rama sin Kyber.
- Posible rotación de un almacén Kyber distinto del consumido por libsignal.
- Ambos compresores usan DEFLATE raw; el nombre `GZip` no prueba una
  incompatibilidad.

## Entorno y rutas para retomar

- Proyecto: `SecureChatKeyboard/SecureChatKeyboard.xcodeproj`.
- Scheme: `SecureChatKeyboard`.
- Simulador de pruebas: `FFA638DC-9CD4-4850-A8C8-5FB2799E6B69`
  (R00ted iPhone 16 Pro, iOS 18.5). Verificar estado antes de usarlo.
- DerivedData:
  `/private/var/folders/q7/5hp4_n6j443d_3099fzbjnf00000gn/T/opencode/securechat-ios-build`.
- Fuentes oficiales/fixture temporal:
  `/private/var/folders/q7/5hp4_n6j443d_3099fzbjnf00000gn/T/opencode/securechat-libsignal`.
- Código de protocolo duplicado:
  `SecureChatKeyboard/{SecureChatKeyboard,KeyboardExtension}/Shared`.
  Mantener ambas copias coherentes.
- Pruebas: `SecureChatKeyboard/SecureChatKeyboardTests/SignalUpgradeTests.swift`.
- Generador legado: `Tools/LegacySignalFixture.swift`. Solo claves sintéticas.
- Fixture: `SecureChatKeyboard/SecureChatKeyboardTests/legacy-0.87.1.json`.
  SHA-256: `74c299188ada976f909af06cc8d06ead58c2a03b03176cee7ed0c04768d329e7`.
  FFI legado de simulador usado:
  `943a7025fcf7a5985bce80cc05e80087b2e6c5d15ac99c913464e2c1726a0a1c`.
- Referencia oficial:
  <https://github.com/signalapp/libsignal/tree/v0.109.1/swift>.

Para regenerar el fixture, compilar el generador con todas las fuentes
archivadas de `SecureChatKeyboard/LibSignalClient`, `-module-name
SecureChatKeyboard -swift-version 5 -parse-as-library`, target
`arm64-apple-ios18.5-simulator`, SDK de `xcrun --sdk iphonesimulator
--show-sdk-path`, `-I SignalFfi -L SignalFfi/simulator -lsignal_ffi`.
Ejecutar el binario con `xcrun simctl spawn SIMULADOR_ARRANCADO BINARIO`
y guardar stdout JSON. La aleatoriedad produce otro hash; actualizar la
evidencia y ejecutar los tests si se sustituye el fixture.

## Registro de avances

### 2026-12-06 — Plan y checkpoint inicial

- Documentado orden, puertas de salida, riesgos y evidencia existente.
- Próximo paso exacto: integrar el fixture 0.87.1 en tests, comprobar que
  0.109.1 puede recargar esa sesión y descifrar su respuesta; después
  completar revisión de persistencia antes del commit de fase 1.
- Commits: el historial de este archivo identifica cada checkpoint
  (`git log --oneline -- ios-securechat/HANDOFF.md`).

### 2026-12-06 — Actualización libsignal comprobada

- Plan inicial: commit `fe7478c`.
- Actualización libsignal: commit `662c395`.
- App y extensión enlazan fuentes/FFI oficiales **0.109.1**; lockfile fija
  revisión `10415b1cce9e96880e6c0161d0380ec133790efc`.
- `test_sim`, selección `SecureChatKeyboardTests/SignalUpgradeTests`,
  paralelismo desactivado: **4/4 aprobados** en iOS 18.5.
- El caso sin privada Kyber falla con `invalidKeyIdentifier` y no crea
  sesión: no se confunde el tipo de ciphertext con una prueba de PQ.
- El fixture generado por 0.87.1 se carga y descifra con 0.109.1, y
  conserva la identidad. No cubre todos los estados antiguos posibles.
- `xcodebuild ... -configuration Release -destination generic/platform=iOS
  CODE_SIGNING_ALLOWED=NO build`: **BUILD SUCCEEDED**.
- Advertencias de build: extracción de AppIntents omitida por no enlazar
  AppIntents; ningún error de compilación en estas ejecuciones.
- Revisión detectó un riesgo adicional preexistente: lecturas Keychain
  fallidas se tratan como ausencia y pueden regenerar la clave maestra.
  Se está corrigiendo en un checkpoint de persistencia separado.
- **Siguiente paso:** completar lecturas fail-closed y comprobar que la
  recarga no pisa estado ilegible. La fase 2 sigue sin empezar.

### 2026-12-06 — Recarga segura en preparación, todavía no aprobada

- `SignalStoreManager.readAccount` distingue ausencia total, lectura
  fallida y cuenta incompleta; los tests inyectan diccionarios sin IO real.
- `reloadAccount` prepara el store completo antes de publicarlo y no
  borra/reinicializa al fallar. `initialize` también comprueba ausencia.
- Se han añadido casos de prueba para IO no disponible, campos ausentes,
  JSON corrupto, IDs negativos/fuera de rango, identidad/Kyber conservadas
  y sesión corrupta. Primera ejecución integrada: **27/27 aprobados**.
- APIs checked de Keychain/App Group entregadas y revisadas; revisión
  independiente de la recarga todavía pendiente.
- Pendiente explícito: coordinación entre procesos y persistencia de
  callbacks/ratchet no quedan resueltas por esta carga completa en RAM.
- Próximo paso: revisar entregas, ejecutar todos los tests y repetir
  build Release; solo entonces crear el siguiente commit.

### 2026-12-06 — Base de almacenamiento revisada

- Commit: `bac0802`.
- Lecturas checked: `nil` únicamente para ausencia comprobada; errores
  Keychain, de directorio, de descifrado y de JSON se propagan.
- Guardar una clave ya no borra el valor anterior antes de actualizarlo.
- La clave maestra se consulta, no se conserva en caché; no se regenera
  ante error, longitud inválida o archivos existentes. Una carrera de
  creación reutiliza la clave ganadora sin sobrescribirla.
- Tradeoff: más lecturas Keychain frente a la caché antigua, evitando usar
  una clave retirada por un reset. La carga fuera del hilo UI se abordará
  en fase 2.
- Las cargas legacy JSON son solo lectura: no hacen migración automática.
  Si faltase la clave maestra con archivos existentes, escribir queda
  bloqueado; una migración de esa situación requeriría tratamiento explícito.
- Verificación propia, `test_sim` del target unitario completo:
  **27 aprobados, 0 fallos** (16 de almacenamiento, 6 de recarga,
  4 de libsignal y 1 placeholder preexistente).
- Este commit incorpora solo la base de almacenamiento y sus 16 tests;
  la conexión de recarga del protocolo se mantiene en un commit separado.

### 2026-12-06 — Correcciones de la revisión de recarga

- La revisión encontró cuatro casos no cubiertos por las 27 pruebas:
  prekeys protobuf vacías/privada ausente, contadores que podían desbordar,
  contactos con ID inválido y nombres de dirección con puntos.
- Corregidos sin borrar ni normalizar datos: se decodifican las claves
  internas antes de activar la cuenta; se validan contadores/contactos;
  el sucesor de ID se calcula con overflow comprobado antes de guardar;
  el dispositivo se separa por el último punto de la dirección.
- Añadida inyección de almacenamiento para probar **los métodos reales**
  `reloadAccount` e `initialize` con errores, contando lecturas/escrituras.
  No se usan los singletons ni el Keychain real en estas pruebas.
- Ejecución propia del target unitario: **34/34 aprobados**, ahora
  13 de recarga + 16 de almacenamiento + 4 de libsignal + 1 placeholder.
- Build Release para dispositivo sin firma repetido tras las correcciones.
- Solicitada revisión final del diff corregido. Hasta su cierre, no aprobar
  la fase 1 ni empezar la implementación del teclado.

### 2026-12-06 — Recarga aprobada; puerta de fase 1 cerrada

- Commit: `370f3dd`.
- La segunda revisión encontró una regresión del nuevo validador:
  `[signed 0,1]` con metadata `active=0,next=1` era posible con el escritor
  antiguo tras una rotación seguida de un fallo de cifrado.
- Corregida: el contador siguiente se adelanta **solo en RAM**, cuando
  hace falta, por encima de los IDs guardados. No se promueve otra clave
  activa ni se modifican archivos.
  Valores negativos y agotamiento del rango siguen siendo errores.
- Regresión ejecutada con ambos records reales: identidad y records
  conservados; metadata en disco sigue `active=0,next=1`, en RAM es
  `active=0,next=2`; la recarga real no realiza escrituras ni reinicializa.
- Pruebas finales propias: **35 aprobadas, 0 fallos**
  (14 recarga + 16 almacenamiento + 4 libsignal + 1 placeholder).
- Build Release para `generic/platform=iOS`, sin firma:
  **BUILD SUCCEEDED**. Paridad de ambas carpetas `Shared` y
  `git diff --check`: correctos.
- Se cierra la fase 1 para continuar el trabajo, **no se autoriza una
  publicación**: quedan pruebas físicas, casos históricos adicionales,
  coordinación multiproceso y persistencia de callbacks de fase 3.
- **Siguiente paso:** fase 2, comenzar por las regiones táctiles y la
  contradicción de altura, sin tocar todavía el formato iOS–Android.

### 2026-12-06 — Inicio de fase 2, cambios aún no aprobados

- Trabajador asignado a `KeyboardExtension/Keyboard/KeyboardView.swift`
  y, si hace falta, un helper geométrico compartido y tests propios.
  Alcance: partición táctil sin huecos/solapamientos y filas adaptadas a
  la altura disponible. No cambiar aún acentos, rollover ni `touchDown`.
- Guía consultada: Modern Web Guidance `form-factor-adaptation`;
  principio aplicable de evitar solapamientos y no extender hit areas
  más allá del teclado. UIKit y medidas nativas, no CSS.
- En paralelo, preparado el cambio pequeño de enrutamiento:
  `E2EEStripDelegate.insertIntoHost` para ciphertext/invitaciones;
  `KeyboardViewDelegate.insertText` sigue destinando teclas al campo activo.
- El cambio de enrutamiento está **sin commit y sin build posterior**;
  requiere verificar ambos targets. No afirmar prueba manual de inserción.
- Próximo paso: revisar geometría, ejecutar tests/builds y guardar los
  cambios en commits separados antes de abordar seguimiento por dedo.

### 2026-12-06 — Salida cifrada separada del borrador

- Commit: `38e21d3`.
- `E2EEStripDelegate.insertIntoHost` envía ciphertext e invitaciones
  directamente a `textDocumentProxy`. Las pulsaciones siguen pasando por
  `KeyboardViewDelegate.insertText`, que conserva el destino activo.
- Revisados ambos puntos de salida de cada copia de `E2EEStripView` y el
  único delegado implementado. No se modifica cifrado, claves ni formato.
- Build de app/extensión incluido en `test_sim`: **43/43 aprobados**
  (los 35 anteriores y 8 de geometría todavía en revisión).
- Límite: no es una prueba manual de inserción en una aplicación host.
  La regresión de destino se verificó en el flujo de código; queda su
  comprobación manual junto al resto de interacciones del teclado.
- La geometría sigue sin aprobar: el probe UIKit detectó una región
  vacía tras cambiar a números, pese a pasar los tests del helper.
  Se está corrigiendo antes de su commit independiente.

### 2026-12-06 — Regiones táctiles aprobadas en pruebas programáticas

- Commit: `a1ee7fb`.
- Partición por puntos medios de filas/teclas, sin invadir la tira E2EE.
  `hitTest` y `point(inside:)` usan el mismo propietario. La barra
  espaciadora no expande su zona por encima de sus vecinos.
- Filas `.fillEqually`: se retiran los 42 pt obligatorios incompatibles
  con el área de 216 pt. No se rediseñan las teclas ni los controles.
- El primer probe descubrió una captura prematura de frames cero al
  cambiar a números. Corregida con invalidación desde teclado/teclas y
  captura diferida en la siguiente consulta, sin forzar layout por evento.
- Verificación propia final: **43/43 tests**, **BUILD SUCCEEDED** de
  Release genérico sin firma, helpers idénticos y `git diff --check`.
- `Tools/KeyboardHitTestProbe.swift`: **493.560 puntos UIKit comprobados**,
  propietario único, nueve anchos sucesivos sobre la misma instancia,
  cambios letras/números/símbolos, límites y rechazo antes del layout.
  Anchos usados: 320, 375, 430 y 768 pt; altura 216 pt.
- El probe invoca handlers registrados directamente: **no prueba
  distribución de eventos físicos, VoiceOver ni latencia**.
- Modern Web Guidance `form-factor-adaptation`: partición nativa para
  cumplir “extended hit areas do not overlap each other or reach past
  the edge of the screen”. No se trasladan medidas CSS a UIKit.
- **Siguiente paso:** confirmación única por dedo y acentos; después
  borrado/cancelación y propietario serial de E2EE. Fase 3 no iniciada.

Para repetir el probe desde la raíz, con el simulador indicado arrancado:

```sh
ROOT=/private/var/folders/q7/5hp4_n6j443d_3099fzbjnf00000gn/T/opencode
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library \
  -target arm64-apple-ios18.5-simulator \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  ios-securechat/SecureChatKeyboard/KeyboardExtension/Keyboard/KeyboardView.swift \
  ios-securechat/SecureChatKeyboard/KeyboardExtension/Shared/Util/KeyboardHitRegions.swift \
  ios-securechat/SecureChatKeyboard/KeyboardExtension/Shared/Util/KeyboardPressState.swift \
  ios-securechat/Tools/KeyboardHitTestProbe.swift \
  -o "$ROOT/keyboard-hit-test-probe"
xcrun simctl spawn FFA638DC-9CD4-4850-A8C8-5FB2799E6B69 "$ROOT/keyboard-hit-test-probe"
```

### 2026-12-06 — Confirmación y cancelación en preparación

- Trabajador implementando una confirmación por dedo, deslizamiento entre
  teclas de texto y acentos sin insertar previamente la base.
  Política de rollover: otro dedo de texto confirma una vez la selección
  pendiente anterior; el posterior `up` del dedo consumido no la repite.
- En paralelo, preparados callbacks para cancelar al cambiar entre campos
  internos, cambiar `documentIdentifier` o desaparecer el teclado.
  No se cancela por cualquier notificación de texto: las propias
  inserciones también pueden generarlas.
- `Tools/KeyboardControllerProbe.swift` ejecutó el controlador real con
  backend, vistas y proxy sintéticos: ruta ciphertext→host, rechazo de
  insert/delete/newline antiguos, cambios de documento y desaparición.
  El harness suministra `UIInputView`; no utiliza una cuenta ni host reales.
- El probe compilado para iOS 18.5 avisa de `traitCollectionDidChange`
  deprecado desde iOS 17. El proyecto conserva iOS 16; no se ha cambiado
  esa API preexistente en este incremento.
- Detectado al revisar: la antigua “eliminación de palabra” hacía tres
  callbacks seguidos. Tras cancelar en el primero, los siguientes podían
  actuar sobre el nuevo documento. Debe quedar un solo borrado por paso
  y comprobarse que un display link invalidado no vuelve a despachar.
- **Sin aprobación/commit todavía:** faltan entrega/revisión de 2b,
  ejecutar los nuevos tests de destinos y repetir suite/build integrados.

### 2026-12-06 — Pruebas integradas de pulsaciones, revisión final pendiente

- Entrega 2b recibida: estado por dedo, texto al levantar/rollover,
  deslizamiento y acentos; popup contenido dentro del teclado.
- Borrado pasa a un hold identificado, armado antes de llamar al delegado.
  Una cancelación reentrante elimina tanto el hold como el display link.
  Se emite una sola eliminación por tick, sin lotes de tres callbacks.
- Todavía conserva la espera nominal anterior de **0,65 s**. Reducirla a
  una sola espera de 0,4 s será un cambio separado, no una mejora medida.
- Ejecución propia del target unitario: **60 aprobados, 0 fallos**
  (35 previos + 8 geometría + 15 estado de pulsaciones/borrado + 2 destinos).
- Repetidos ambos probes del trabajador: **493.560 puntos UIKit** y
  confirmación/acentos/casing/timers/rollover/borrado, ambos aprobados.
- Ampliado `KeyboardControllerProbe.swift` para compilar **controlador y
  teclado reales juntos**. Solo backend, tira y proxy son dobles de prueba.
  A→B antes de down y durante repeat: cero borrados en B por el gesto
  anterior, incluidos ticks y links obsoletos; un hold nuevo sí funciona.
  También comprueba destinos internos, desaparición y notificaciones
  propias sin perder la pulsación pendiente. **PASS**.
- Release genérico sin firma: **BUILD SUCCEEDED**. Ambas carpetas `Shared`
  y ambas tiras idénticas; `git diff --check` correcto.
- **Pendiente:** revisión final independiente antes de commits. Estos
  probes no prueban entrega física de `UITouch`, VoiceOver, un host real
  ni cadencia/latencia medida. La fase 2 sigue abierta.

### 2026-12-06 — Revisión bloquea la continuación de un lote cancelado

- La revisión encontró otra continuación, ahora en `touchesBegan`:
  si dos dedos llegan en el mismo set y el primero cancela por A→B,
  el bucle podía registrar el segundo después de cancelar y actuar en B.
  Los probes anteriores llamaban a los handlers de uno en uno.
- Corrección solicitada: generación de cancelación para abandonar el
  resto del lote; router común de muestras (ID, punto, tiempo) utilizado
  tanto por `UITouch` real como por el probe, sin fabricar touches.
- Regresión requerida: lote de varios IDs, cancelación reentrante en el
  primero, cero rearmados/emisiones posteriores del mismo lote; un lote
  nuevo sí funciona. Cubrir tanto Delete como rollover de texto.
- **2b no aprobado.** Los 60 tests y Release anteriores no certifican esta
  corrección pendiente. Repetir pruebas/probes/build después de revisarla.

### 2026-12-06 — Revisión cerrada; base de estado aprobada

- Base de estado y tests: commit `7bb7518`.
- Corregida la continuación por generación compartida de evento.
  `touchesBegan` registra `UIEvent.timestamp` antes de despachar tanto texto
  como especiales. Cancelar invalida iteraciones y sublotes de otras
  teclas del mismo evento; un timestamp posterior permite un gesto nuevo.
- Revisor independiente re-derivó Delete+Delete, Delete→Text entre teclas,
  rollover y especiales: **aprobado, sin otro bloqueante**.
- Verificación propia final posterior a la corrección:
  **60/60 tests**, tres probes aprobados y **BUILD SUCCEEDED** Release.
  Paridad de copias y `git diff --check` correctos.
- Primer commit de este checkpoint: solo `KeyboardPressState`,
  `KeyboardDeleteRepeatState` y sus **15 tests**. La integración UIKit y
  la cancelación del controlador se guardarán juntas a continuación:
  pasar a confirmación al levantar sin cancelar cambios de destino sería
  un estado intermedio inseguro.
- Sin cambios de protocolo/PQXDH ni wire format. Siguen pendientes
  validación física/VoiceOver y trabajo E2EE fuera del hilo UI.

### 2026-12-06 — Integración de pulsaciones y destinos aprobada

- Integración: commit `4432ae5`.
- Conectados los estados a `KeyView` y `KeyboardViewController`.
  Texto/espacio se confirman al levantar o por rollover; la selección
  capturada conserva mayúsculas y no duplica la base al elegir acentos.
- Cancelación idempotente y reentrante en cambio de documento, campo
  interno, modo, tamaño y desaparición. Delegados UI aislados en main.
- Borrado asociado al dedo y al display link vigente, una emisión por paso;
  ninguna continuación del evento cancelado puede rearmarlo.
- `KeyboardDestinationTests` ejercita las tres entradas internas reales.
  Los probes añaden handlers UIKit, acentos, activación accesible directa
  y controlador+teclado reales con proxy/backend/tira sintéticos.
- Evidencia aprobada: **60/60 tests**, probes `KeyboardHitTestProbe`,
  `KeyboardPressProbe` y `KeyboardControllerProbe`, y Release sin firma.
- **Siguiente cambio pequeño:** espera inicial de borrado de 0,65 a 0,4 s
  en el estado puro, con pruebas de frontera; no atribuirlo a una medición
  de latencia física. Después, tickets de resultados y propietario E2EE.
- Validación manual aún pendiente: dos dedos rápidos, pulsación mantenida
  con acentos, cambio de campo mientras se borra, ocultar/reabrir teclado,
  VoiceOver y ciphertext en una aplicación host real.

### 2026-12-06 — Borrado con una sola espera aprobado

- Commit: `2429c2e`.
- Estado puro: primer repeat tras **0,4 s**, sin sumar los antiguos 0,25 s
  del recognizer. Se conservan aceleración, límite mínimo y una sola
  emisión por tick. No se elimina el margen de seguridad del toque corto.
- Nueva prueba de frontera: nada hasta 0,399 s, primer repeat a 0,4 s,
  sin repetición duplicada en ese instante y aceleración posterior.
- Verificación propia final: **61/61 tests**, los tres probes aprobados,
  helpers idénticos, `git diff --check` y **BUILD SUCCEEDED** Release.
- La cifra describe temporización configurada, no latencia física medida.
- **Siguiente paso:** gate/tickets de entrega con tests deterministas,
  todavía sin activar background. Después, propietario serial y migración
  completa de consumidores; no empezar fase 3 antes de cerrar fase 2.

### 2026-12-06 — Base de tickets aprobada, aún sin integración UI

- Commit: `f891307`.
- `KeyboardDeliveryGate` mantiene un solo ticket activo por vista.
  Los tickets encapsulan identidad, generación de contexto y documento.
- Invalidar conserva ocupado hasta que termina la operación; `finish`
  consume solo su ticket antes de permitir entrega. Una completion vieja
  o duplicada no libera ni entrega el trabajo nuevo.
- Re-derivadas las transiciones: oculto, doble begin, invalidación, A→B→A,
  desaparecer/reaparecer y edición/undo Unicode. El caller debe observar
  las invalidaciones y conservar una instancia autoritativa serializada.
  Un cambio de contexto no observado no se convierte en detectable por
  usar un ID; esto queda documentado como límite del helper.
- Verificación propia iOS: **74/74 tests** (61 anteriores + 13 de tickets),
  helpers idénticos, `git diff --check` y **BUILD SUCCEEDED** Release.
- Solo base y tests: **no está conectada a UIKit ni se ha movido trabajo
  criptográfico a background**. Invalidar entrega no deshace el ratchet.
- **Siguiente paso:** conectar el gate a contexto y acciones de la tira,
  probar entrega condicionada al host y conservar entradas ante errores;
  después activar el propietario serial con todos sus consumidores.

### 2026-12-06 — Autoridad de entrega conectada y aprobada

- Commit: `251e1ae`.
- Una instancia de `KeyboardDeliveryGate` en el controlador principal:
  visibilidad, documento, selección, texto y ediciones propias invalidan
  los tickets. La tira notifica campo, cada asignación de texto, contacto,
  encoding, formulario y navegación.
- `finishOperation` consume solo su ticket antes de insertar al host,
  sin cambiar al campo interno ni aceptar dos veces el mismo resultado.
  Con una tecla o borrado pendientes rechaza la entrega y libera el ticket,
  pero no cancela ese gesto del usuario.
- Ejecución propia integrada: **77/77 tests** (74 anteriores y 3 nuevos de
  la tira real), tres probes aprobados y **BUILD SUCCEEDED** Release.
  El probe del controlador compila también `KeyboardDeliveryGate.swift`;
  solo backend, tira y proxy son sintéticos. Copias y whitespace correctos.
- Revisión independiente aprobada: re-derivadas las trazas de contexto,
  A→B→A observado, ocupación, carácter/borrado pendientes y entrega única.
- **Todavía sin activación E2EE:** los handlers criptográficos
  siguen en la ruta síncrona anterior. Los tickets preparan la autoridad
  contextual; no certifican aún las entregas de esos handlers.
- Siguiente paso: propietario serial y migración completa de consumidores.
  Un A→B→A completamente inobservado sigue fuera de garantía. Ninguna
  prueba aquí verifica touch físico, VoiceOver o un host real.
- Modern Web Guidance `ime-safe-enter-submit`: adaptación del principio
  “If the user is composing text, return early.” a pulsaciones pendientes
  nativas, conservando el gesto en vez de cancelarlo para entregar ciphertext.

### 2026-12-06 — Preparación del propietario serial

- Antes de activar la cola, aislar el diagnóstico manual: su implementación
  actual usa la cuenta real y puede cifrar para un contacto existente,
  pese al comentario “in memory”. Se reemplazará por peers desechables
  sin Keychain/App Group; la firma usada por el botón se conservará.
- El propietario resolverá cada solicitud con el manager vigente al
  ejecutarla, sin capturar referencias del momento de envío.
- Reset explícito: sustituir primero el manager por uno vacío y ejecutar
  los borrados con errores propagados; ante fallo parcial, mantener estado
  bloqueado y no inicializar ni declarar éxito. `init(store:)` no realiza
  IO; `initialize()` sí desactiva y comprueba almacenamiento.
- Solo diseño y preparación, sin reset ejecutado ni concurrencia E2EE
  activada. La última evidencia integrada sigue siendo **77/77 tests**.
- Base del propietario asignada: requests/respuestas de valor, creación
  dentro de cola serial privada, contacto resuelto al ejecutar, snapshot
  junto con cada resultado y completion en main. No migrar UI parcialmente.
- Bloqueante preexistente confirmado al leer `decrypt`: un envelope mixto
  continúa tras `processPreKeyResponse == false`. Corrección y regresión
  separables solicitadas: rechazar la actualización inválida antes de
  descifrar; no cambiar el formato ni ocultarlo como simple offloading.
- Para la futura integración de portapapeles, Context7/Apple documenta que
  `changeCount` puede actualizarse al final del event loop. Es un guard de
  cambios observados, no una comparación/escritura atómica entre procesos.
  Las escrituras propias deben invalidar contexto explícitamente; ninguna
  completion obsoleta puede borrar el borrador ni reintentar cifrado.

### 2026-12-06 — Diagnóstico manual realmente desechable aprobado

- Commit: `1ee4642`.
- `E2EProtocolTest.run()` conserva su firma, pero ya no utiliza el manager,
  contactos, Keychain ni App Group de la cuenta. Crea dos peers locales
  independientes con libsignal 0.109.1 y los descarta al terminar.
- Verificadas firma Kyber inválida y privada Kyber ausente: error esperado
  y ninguna sesión creada; primer mensaje PreKey y respuesta Whisper con
  igualdad de bytes Unicode. RAW/Base64/Fairy comparan el envelope completo.
- Cualquier fallo devuelve la etapa exacta y `passed=false`; ya no se
  presenta como éxito un encoder fallido. El test ejecuta dos diagnósticos
  nuevos y comprueba las 15 etapas de cada uno.
- Revisión propia y pruebas integradas aisladas sobre `251e1ae` más estos
  dos archivos: **78/78 tests** y **BUILD SUCCEEDED** Release sin firma.
  Los archivos probados se compararon byte a byte con los que se guardan.
- Copia de prueba conservada en
  `/private/var/folders/q7/5hp4_n6j443d_3099fzbjnf00000gn/T/opencode/diagnostic-review.P5dQFk`.
  Evita mezclar esta evidencia con el propietario en desarrollo.
- Sigue siendo síncrono hasta migrar su llamador. Valida PQ y encodings
  locales, no la cuenta persistida, un host real ni Android. No se ha
  ejecutado ningún reset ni cambiado el formato.

### 2026-12-06 — Guard PQ aprobado; propietario bloqueado por revisión

- Guard mixed y sus tests: commit `9bcf18c`.
- `decrypt` rechaza un envelope mixto si falla su actualización de claves.
  Dos regresiones con managers reales y almacenamiento desechable:
  Kyber ausente/firma inválida no cambian historial ni consumen el
  ciphertext válido; un envelope mixto válido sigue descifrando.
- Verificación propia aislada del guard, sin incorporar el servicio:
  **80/80 tests** y **BUILD SUCCEEDED** Release. La copia QA anterior
  contiene ahora estos dos tests y los guards, además del diagnóstico.
  La revisión independiente confirma el guard; se guarda por separado.
- Base del servicio: backend creado en cola serial privada, solicitudes y
  resultados de valor, snapshot inseparable de la operación, completion
  en main y resolución de contactos al ejecutar. Errores de recarga/reset
  bloquean mutaciones y no exponen arrays antiguos.
- Verificación propia del conjunto: **90/90 tests** y Release aprobado
  (78 anteriores + 2 mixed + 10 propietario/backend). Los logs de error
  esperados de entradas corruptas y Kyber inválido no son tests fallidos.
- El trabajador aportó además una contraprueba de codec fallido con
  fuente sustituida en un harness temporal: no forma parte de esos 90.
- **Sin aprobación/commit del propietario todavía.** La revisión detectó
  que `validate` comprueba presencia, pero no la firma criptográfica:
  un record Kyber estructuralmente válido con firma alterada puede cargarse
  y producir una invitación saliente inválida; un invite desconocido con
  esa firma también podía presentarse al formulario.
- Corrección solicitada: verificar firmas de preclave EC y Kyber contra la
  identidad, sin mutar sesiones ni procesar otra vez el bundle. Añadir
  regresiones para registros almacenados alterados y remitente desconocido.
  Los 90 tests anteriores no certifican esta corrección pendiente.
- Su singleton no se
  usa desde UI; no se ha activado background sobre la cuenta productiva.
- Revisión del próximo paso UI: después de consumir el ticket e invocar
  el proxy, comprobar de nuevo revisión local y destino observado antes
  de copiar/limpiar. Un callback síncrono reentrante puede cambiar el
  borrador aunque todo ocurra en main. No borrar antes de insertar.
- Mantener cache neutral del snapshot separada de efectos contextuales,
  conservar el borrador ante fallos y no repetir automáticamente cifrado.
  `changeCount` no convierte la limpieza diferida del clipboard en atómica.

### 2026-12-06 — Propietario serial y firmas aprobados, sin activación UI

- Base aprobada: commit `e377c7a`.
- Cerrado el bloqueo de la revisión: el validador común parsea identidad,
  preclave EC firmada y Kyber; verifica ambas firmas sobre las claves
  públicas serializadas. Excepción y `false` se rechazan explícitamente.
- Se comprueba antes de codificar salida, presentar un invite desconocido
  o añadir un contacto. Sin procesamiento extra del bundle ni mutación
  criptográfica durante la validación. Kyber ID `0` continúa válido.
- Nuevas regresiones: records persistidos con firmas alteradas, firmas de
  longitud incorrecta, claves malformadas y almacenamiento sin cambios al
  rechazarlas. Firmas válidas con ciphertext inválido siguen devolviendo
  el snapshot de los cambios parciales, sin fingir rollback.
- Revisión independiente final aprobada. Verificación propia final:
  **94/94 tests** (80 previos + 14 del propietario/backend) y
  **BUILD SUCCEEDED** Release sin firma; copias idénticas y diff correcto.
- **Todavía no activa background productivo.** La UI no llama al servicio;
  falta migrar carga, acciones, listas/celdas, app y resets, y cerrar el
  singleton raw antes de activar todas las rutas.
- Próximo incremento: migración completa con validación posterior al
  proxy, caché neutral separada y pruebas de clipboard/reentrancia. El
  diagnóstico aislado también debe salir de main. Fase 3 no iniciada.

### 2026-12-06 — Migración completa UI en preparación, sin aprobar

- Trabajador asignado a controlador, tiras y pruebas UIKit: tickets,
  revisiones locales y posvalidación del destino después de callbacks
  síncronos del proxy/clipboard; caché neutral separada de efectos de UI.
- Decisión comunicada: no vaciar automáticamente clipboard al recibir,
  incluido mensaje propio. Conserva una copia nueva potencial; el
  ciphertext copiado permanece hasta que el usuario lo sustituya.
- Preparada la app: snapshots de valor, ocupación para impedir solicitudes
  duplicadas y resets únicamente mediante confirmación y servicio.
  Los fallos no anuncian éxito ni inicialización; los mensajes visibles
  evitan incluir los detalles internos del backend.
- Diagnóstico y flag de lanzamiento pasan a una cola privada desechable,
  con resultado en main. Añadida prueba async, aún sin ejecución integrada.
- Retirado `SignalProtocolManager.shared` y su constructor implícito:
  todos los accesos productivos deben quedar detrás del propietario.
- Typecheck propio Swift 5/iOS 16 de todos los `Shared` de la app más
  `ContentView` y diagnóstico: aprobado. **No equivale a build completo**;
  la migración UIKit continúa. No ejecutar/publicar este estado parcial.
- Revisión estática de la app aprobada. Pendientes entrega/revisión UIKit y suite,
  probes y Release integrados antes del siguiente commit.
- Modern Web Guidance `forms`: “disable the button after a valid submission
  is clicked to prevent double-posts”; aplicado al estado ocupado de las
  acciones de cuenta, sin deshabilitar la edición del teclado.

### 2026-12-06 — Wrapper asíncrono del diagnóstico aprobado por separado

- Commit: `6ba8081`.
- `runAsync` ejecuta el diagnóstico desechable en una cola privada y entrega
  una sola respuesta en main; `run()` se conserva para las pruebas existentes.
  La aserción de cola impide ejecutarlo accidentalmente en main.
- Prueba nueva: el retorno no es inline, llega una vez al hilo principal y
  conserva los chequeos PQ/Unicode/encodings. Revisión estática aprobada.
- QA aislada sobre `e377c7a` más únicamente wrapper y test:
  **95/95 tests** y **BUILD SUCCEEDED** Release sin firma. Ambos archivos
  comparados byte a byte con la copia validada antes del commit.
- Evidencia conservada en
  `/private/var/folders/q7/5hp4_n6j443d_3099fzbjnf00000gn/T/opencode/async-diagnostic-review.gKr0Z4`.
- Solo preparación: la conexión del botón y del flag a este wrapper sigue
  en la migración UI sin commit. Los 95 tests no certifican esa integración.
- El harness aislado adicional de app/owner pasó **18/18**; inicialmente
  no compiló por faltar el plugin de macros de Testing. Se corrigió
  extrayendo solo la clase XCTest para ese harness; la suite Xcode completa
  anterior sí compila y ejecuta el archivo original sin cambios.

### 2026-12-06 — Integración UI entregada; revisión y corrección pendientes

- Controlador y ambas tiras migrados a solicitudes/snapshots. Carga explícita
  al aparecer; ningún acceso al manager raw ni codec desde esos consumidores.
- Preflight antes de desactivar campos, finalización por ticket y posguard
  de revisión/destino/clipboard después del proxy y del setter. Una entrega
  duplicada no reproduce el snapshot ni libera el trabajo siguiente.
- Verificación propia de esta entrega: **108/108 tests**, Release sin firma,
  probes de hit-test/pulsaciones/controlador y **12/12 escenarios** con
  tira + controlador + teclado reales; también **12/12** con delegate fake.
- Los probes usan respuestas del servicio, portapapeles y proxy sintéticos.
  La liberación de la vista usa owner fake. No prueban multitouch físico,
  VoiceOver ni el documento de una aplicación de mensajería real.
- Hallazgo propio antes de aprobar: `flashInfo` solo escribe la etiqueta
  de la vista principal; al fallar añadir un contacto, ese contenedor está
  oculto. Los tests comprueban su texto, pero no que el error sea visible.
  Corregir feedback en el modo actual y añadir regresión de visibilidad.
- **Sin commit de integración todavía.** Los 108 tests no cubren ese fallo;
  falta cerrar revisión, corregir y repetir comprobaciones afectadas.

### 2026-12-06 — Integración completa UI aprobada en laboratorio

- Commit: `890dcc4`.
- Cerrado el único bloqueante de revisión: errores localizados en el panel
  activo después de reconciliar el snapshot. La limpieza de datos sensibles
  no oculta el error; se conservan campos y navegación. Las pruebas nuevas
  comprueban todos los ancestros del label, no solo su texto.
- Revisión independiente del baseline y de la corrección aprobadas.
  Verificación propia final: **111/111 tests**, **BUILD SUCCEEDED** Release
  sin firma, paridad de Shared/Strips y `git diff --check`.
- Probes propios aprobados: geometría, pulsaciones y controlador; integración
  con **15/15 escenarios** de tira + controlador + teclado + gate reales,
  y los mismos **15/15** con delegate fake. Respuestas del servicio,
  portapapeles y proxy son sintéticos; liberación de vista usa owner fake.
- Evidencia del último probe:
  `/private/var/folders/q7/5hp4_n6j443d_3099fzbjnf00000gn/T/opencode/keyboard-service-ui.ipdgBD/correction1/parent-check.log`.
  El control negativo del trabajador compila la tira anterior y falla
  exactamente en la aserción de visibilidad; no es un fallo de compilación.
- App, controlador y tiras usan solicitudes de valor y snapshots; se elimina
  `SignalProtocolManager.shared`. Carga, crypto, codecs, historial,
  fingerprint y resets se ejecutan bajo el propietario serial por proceso.
  El botón/flag de diagnóstico usan el wrapper desechable fuera de main.
- Reset sigue requiriendo confirmación; un error no anuncia identidad nueva
  ni éxito. No se ha ejecutado un reset sobre una cuenta real ni cambiado
  el formato o la exigencia de firmas EC/Kyber.
- Conservación deliberada: receive no vacía clipboard. Si `changeCount`
  publica inmediatamente incluso la escritura propia de ciphertext,
  también se conserva el borrador por seguridad. No hay retry automático.
- El commit integra todos los consumidores juntos: dividir esta activación
  dejaría accesos directos y en background sobre el mismo estado mutable.
  Sin push ni publicación.

### 2026-12-06 — Push autorizado por el usuario

- Petición posterior: «haz push». Subidos los 16 commits aprobados desde
  `a320a78` hasta `890dcc4` a `origin/main`, sin force-push ni tags nuevos.
- Verificado el SHA remoto mediante `git ls-remote`: coincide con el código
  aprobado local. Este checkpoint documental registra ese avance.
- No se ha publicado una versión de la app. Siguen pendientes la puerta
  manual de fase 2 y toda la implementación de interoperabilidad de fase 3.
- `fix16kb.md` continúa sin seguimiento, sin cambios y fuera del push.

### Puerta manual antes de iniciar fase 3

Usar conversación y contactos de prueba; no hace falta resetear cuentas.

- [ ] Escritura rápida con dos dedos, rollover y deslizamiento correctivo:
  ninguna letra duplicada ni perdida en una secuencia conocida.
- [ ] Mantener vocales y elegir acentos; borrar con toque corto y mantenido:
  no aparece primero una letra provisional ni una repetición sobrante.
- [ ] Cambiar campo interno/host o esconder/reabrir mientras se mantiene una
  tecla: el gesto anterior no escribe ni borra en el destino nuevo.
- [ ] Cifrar y, durante la espera, editar el borrador o cambiar de documento/
  portapapeles: el resultado viejo no borra lo nuevo ni aparece en otro chat.
- [ ] Entrega normal en una app host: ciphertext en el host, nunca plaintext
  del campo secreto; error visible sin perder el formulario de contacto.
- [ ] VoiceOver: navegación, activación de controles y anuncio de errores.

Registrar dispositivo/OS, host, pasos y resultado antes de cerrar fase 2.
Los probes no sustituyen estas comprobaciones. Coordinación entre procesos,
persistencia durable y compatibilidad iOS–Android siguen pendientes.

### Arquitectura aplicada para sacar E2EE del hilo UI

- No mover únicamente `reloadAccount` o `encrypt` a una cola global:
  también listas, celdas, logs, app y resets acceden al manager mutable.
- Usar un propietario serial por proceso y snapshots de valores para UI;
  ninguna vista debe recibir stores, records ni el manager.
  Migrar todos los consumidores juntos antes de activar concurrencia.
- Primero añadir tickets de entrega en main: documento, generación de
  visibilidad y revisiones de borrador/contexto. Cubrir A→B→A, doble toque,
  edición durante cifrado y cambio del portapapeles.
- Cancelar una entrega obsoleta no deshace el ratchet ni permite reintentar
  automáticamente. Una finalización vieja no borra el borrador nuevo ni
  inserta en otro destino.
- Bloquear mutaciones si la cuenta está indisponible, también en backend,
  no solo deshabilitando botones. Teclas y edición deben seguir activas.
- La cola será intraproceso, **no** una solución de coordinación App Group
  entre app/extensión. Propagación de errores de persistencia sigue abierta.
- El diagnóstico manual ya está aislado; al migrar su llamador, ejecutarlo
  fuera de main sin compartir stores con la cuenta del usuario.

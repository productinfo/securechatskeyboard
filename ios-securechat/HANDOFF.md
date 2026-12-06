# Handoff: libsignal, respuesta del teclado e interoperabilidad

Actualizado: 2026-12-06. Rama de trabajo: `main`. Base: `a320a78`.

## Contrato de trabajo

- Orden obligatorio: **1. libsignal → 2. teclado → 3. iOS–Android**.
- Mantener PQXDH con preclaves Kyber firmadas. Rechazar bundles incompletos
  o inválidos; no introducir fallback clásico silencioso.
- Conservar identidades, claves, sesiones e historial. Un error de lectura
  no autoriza a borrar datos ni a crear otra identidad.
- Un commit pequeño por cambio lógico, con este handoff actualizado y las
  comprobaciones correspondientes aprobadas. No hacer push ni publicar.
- Separar evidencia ejecutada de análisis estático y pruebas pendientes.
- No tocar `fix16kb.md`: ya estaba sin seguimiento antes de esta tarea.

## Estado actual

**Fase 1 validada en laboratorio; fase 2 en curso; fase 3 sin implementar.**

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
- Suite unitaria completa más reciente: **43/43 aprobados**. Build Release
  para dispositivo sin firma repetido y aprobado tras la última corrección.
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
- [ ] Seguimiento por dedo, rollover y una sola confirmación; deslizamiento
  correctivo y acentos sin caracteres duplicados.
- [ ] Borrado repetido con una sola espera y cancelación al cambiar destino
  o desaparecer el teclado.
- [x] Corregir restricciones de altura y conservar controles accesibles.
- [x] Separar inserción de teclas de salida cifrada hacia el host.
- [ ] Sacar carga/E2EE costosa del hilo UI con un propietario serial;
  impedir resultados tardíos sobre otro documento o borrador.
- [ ] Pruebas deterministas de geometría/estado y validación manual.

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
  ios-securechat/Tools/KeyboardHitTestProbe.swift \
  -o "$ROOT/keyboard-hit-test-probe"
xcrun simctl spawn FFA638DC-9CD4-4850-A8C8-5FB2799E6B69 "$ROOT/keyboard-hit-test-probe"
```

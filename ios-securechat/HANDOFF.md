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

**Fase 1 en curso; fases 2 y 3 todavía sin implementar.**

- iOS anterior: libsignal **0.87.1**, identificado en el binario FFI.
- Android actual: `org.signal:libsignal-android:0.86.5`.
- Candidata iOS: **0.109.1**, release oficial del 2026-12-04.
- Integración preparada en el working tree: Swift Package fijado a esa
  versión y XCFramework oficial con checksum publicado por Signal.
- Las fuentes/bibliotecas antiguas siguen en el repositorio, excluidas de
  la compilación nueva. No se han borrado.
- Build de app y extensión en simulador: aprobado.
- Última ejecución de tests: **3 aprobados, 0 fallos** (incluye la prueba
  vacía preexistente). Las dos pruebas nuevas verifican intercambio PQXDH,
  recarga de sesión creada con la versión nueva y rechazo de firma Kyber
  inválida. **Esto aún no demuestra migración de sesiones 0.87.1.**
- Generado un fixture con el binario 0.87.1 y claves desechables.
  Falta integrarlo y ejecutar la regresión con 0.109.1.
- Preparada la retirada de reinicios/borrados automáticos en varios fallos
  de `reloadAccount`; falta completar la revisión y volver a probar.
- Los cambios de implementación anteriores a este handoff aún no tienen
  commit.

## Plan y puertas de salida

### 1. Actualizar libsignal sin pérdida de estado

- [x] Identificar versión real y revisar fuentes del tag exacto.
- [x] Fijar fuentes y FFI a 0.109.1; checksum en
  `SignalBinary/Package.swift`.
- [x] Adaptar llamadas de app y extensión a las direcciones locales
  requeridas por la nueva API.
- [x] Compilar ambos targets y probar PQXDH/firma Kyber inválida.
- [ ] Probar lectura y uso de sesión serializada por **0.87.1 real**.
- [ ] Revisar fallos de recarga para evitar sustitución de identidades o
  sobrescritura de estado parcialmente leído.
- [ ] Comprobar build para dispositivo sin publicar ni modificar cuentas.
- [ ] Revisar diff y lockfile; commit de actualización validada.

**Puerta:** no iniciar implementación del teclado hasta aprobar la
regresión de sesiones antiguas y los builds. No prometer compatibilidad
total con todos los historiales a partir de un solo fixture.

### 2. Corregir sensibilidad y respuesta del teclado

- [ ] Superficie táctil sin huecos ni solapamientos arbitrarios.
- [ ] Seguimiento por dedo, rollover y una sola confirmación; deslizamiento
  correctivo y acentos sin caracteres duplicados.
- [ ] Borrado repetido con una sola espera y cancelación al cambiar destino
  o desaparecer el teclado.
- [ ] Corregir restricciones de altura y conservar controles accesibles.
- [ ] Separar inserción de teclas de salida cifrada hacia el host.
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
- Referencia oficial:
  <https://github.com/signalapp/libsignal/tree/v0.109.1/swift>.

## Registro de avances

### 2026-12-06 — Plan y checkpoint inicial

- Documentado orden, puertas de salida, riesgos y evidencia existente.
- Próximo paso exacto: integrar el fixture 0.87.1 en tests, comprobar que
  0.109.1 puede recargar esa sesión y descifrar su respuesta; después
  completar revisión de persistencia antes del commit de fase 1.
- Commits: el historial de este archivo identifica cada checkpoint
  (`git log --oneline -- ios-securechat/HANDOFF.md`).

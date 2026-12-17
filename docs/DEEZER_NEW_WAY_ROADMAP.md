# Apollo — roadmap de cierre (deezer-new-way)
2026-12-15 · Solo Apollo iOS. El checkpoint conserva la evidencia histórica.

## Alcance acordado con Mosa
- Deezer: metadatos, Home, Explore, Search global, detalles nativos.
- Audio: ApolloTube (solo audio), JioSaavn y addons instalados, usando el matching, resolutores, reproductor y descargas existentes.
- ApoloEngine es el único motor. No nuevas APIs de ApoloEngine, modificaciones de ApoloFF, MPVKit, ni experimentos de gapless.
- Conservar las opciones de calidad existentes, CD/HiFi y Hi-Res separados, biblioteca y descargas. Podcasts: investigar proveedor por separado, sin añadirlo todavía.
- No añadir configuraciones manuales de fuentes/audio, rutas paralelas, arquitectura experimental ni funciones no solicitadas.

## Ronda activa — estabilidad e identidad musical (2026-12-16)

**Este bloque es el orden de trabajo vigente** tras la autorización de Mosa de aprovechar las prácticas de Monochrome y resolver los fallos físicos de #168. Sustituye el orden operativo anterior (que se conserva abajo como historial y criterios de cierre). Trabajar exclusivamente en `pm01b-diagnostics`; `deezer-new-way` y `main` permanecen intactas hasta revisión y autorización correspondientes. El backlog PM-01 post-merge sigue vigente para mejoras generales fuera de los defectos actuales; se autoriza aquí únicamente el matching y la identidad necesarios para resolver dichos defectos y validar la integración.

Referencia arquitectónica: [Monochrome mobile, revisión aa49530](https://github.com/monochrome-music/mobile/tree/aa49530b0015c20bbb5e40cf898dddfa714aa53d). Adoptar principios probados, no su interfaz, servidor Conductor o motor AVQueuePlayer. El algoritmo público de importación de playlists no es el matching de audio del servidor; no conocemos los algoritmos internos ni está demostrado que Monochrome carezca de bugs.

### Evidencia de partida
- HOME-COLD-01: Kids no inicia desde Home; resolución cancelada antes de los proveedores.
- HOME-SWITCH-02: pantalla Kids mientras continúa el audio de Dracula.
- HOME-PICKS-03: taps en tres títulos de picks no llegan a QUEUE_START; Top Tracks funciona según usuario.
- JACKBOYS-04: siete pistas del álbum sin audio; además se observa discografía fragmentada entre perfiles del catálogo. Separar problema de navegación/identidad de problema de audio.
- RADIO-STALL-05: Te Están Buscando, 383.832 s de pared sin primer audio, dos resultados transport y stop tras tres fallos consecutivos; causa de la espera (deadline, ejecución/suspensión iOS, carrera de tasks) aún abierta.
- RADIO-MATCH-06: seis pistas distintas fallidas de 16 posiciones (9 iniciadas, 1 cancelada por selección manual). Jio/Tube cero candidatos verificados para esos seis; addons verificaron filas de dos IDs sin primer audio. Captura diagnóstica de salsa sólo contiene Dracula, no explica rechazos de esas seis.
- Baseline positiva: 8 pistas de radio llegaron a EOF, 4 transiciones gapless, 263 muestras de reloj sin saltos/gaps/no-unit-rate registrados. No sustituye prueba acústica. El motor no es objetivo de esta ronda.

### R1 — Identidad canónica en toda la aplicación
**Estado: candidato implementado; #169 SUCCESS, 21 controles offline; pendiente cobertura restante y prueba física.**
- [x] Recuperar ID canónico desde keys Deezer válidas de SongEntity, Speed Dial, DownloadedTrackEntity; conservar guard estricto, sin inventar IDs/ISRC. Commit 0be92209.
- [x] Validar proyección real extraída, cola, round-trip de pin y negativos en [#169](https://github.com/Mosas123/Apollo/actions/runs/49743848837).
- [ ] Auditar puntos restantes Home/Top Tracks/picks/Search/Explore/Radio/Library/recientes/descargas/cola persistida y destinos de detalle. Conservar campos y claves que ya existan, no reconstruir evidencia a partir de texto plano; hidratar ID exacto cuando falten datos necesarios.
- Referencia: [modelos de Monochrome](https://github.com/monochrome-music/mobile/blob/aa49530b0015c20bbb5e40cf898dddfa714aa53d/ios/Monochrome/Data/Models.swift) y [biblioteca](https://github.com/monochrome-music/mobile/blob/aa49530b0015c20bbb5e40cf898dddfa714aa53d/core/src/library.rs).
- Criterio: el mismo track conserva ID válido desde cualquier entrada hasta la selección y el catálogo; taps legítimos crean queue/intent; IDs ambiguos y conflictos no se reproducen como otra canción. Cierre físico HOME-COLD-01 y HOME-PICKS-03.

### R2 — Transición y coherencia audio/metadatos
**Candidato implementado; #170 SUCCESS (11 controles), pendiente QA física.**
- Auditar NowPlaying, PlaybackQueue, PlaybackManager y PlayerController: propiedad por generación/identidad, cancelación, pausa del audio anterior, publicación de título/cover/duración/progreso, reintento y resultados tardíos.
- Separar selección solicitada de reproducción confirmada sin rediseñar UI. No mostrar Kids como sonando mientras continúa Dracula; si falla/cancela, restaurar estado coherente o mostrar la selección como no reproducida, sin audio anterior atribuido a ella.
- Referencia: [PlayerEngine.swift de Monochrome](https://github.com/monochrome-music/mobile/blob/aa49530b0015c20bbb5e40cf898dddfa714aa53d/ios/Monochrome/Playback/PlayerEngine.swift#L328-L372), identidad de la instancia de cola y cancelación de preparación; adaptar al motor existente, no operar AVQueuePlayer.
- Criterio: pruebas deterministas A→B, A→B→C, retroceso, cancelación vigente/obsoleta, fallo y retry, cold-start, seek y gapless. Cierre físico HOME-SWITCH-02.

### R3 — Radio y resolución acotada (prioridad crítica)
**#172 SUCCESS: 6 controles R3 y 32 rondas de resolución compartida; pendiente QA física.** Límite inicial de 45 s por consumidor de resolución canónica online (no descarga), carrera Jio/addon acotada a 20 s sin esperar al perdedor; expiración comprobada al volver a foreground y recuperación existente. Límites provisionales sujetos a mediciones físicas, no diagnóstico probado de suspensión o HTTP.
- Trazar deadlines de búsqueda/stream, concurrencia, foreground vs preload, cancelación, espera de transporte y comportamiento de iOS en background. Distinguir tiempo de pared de HTTP efectivamente activo; no afirmar aún causa de los 383 s.
- Adoptar límites coherentes de resolución total y por proveedor a partir de la evidencia y reglas existentes; cancelar trabajo vencido/superado y no aceptar resultados tardíos. No bucles de reintento, no búsquedas descontroladas ni reducir matching para mantener la radio sonando.
- En radio permitir recuperación acotada tras indisponibilidad comprobada; respetar pausa y selección manual y evitar saltar indefinidamente. Revisar qué ocurre al alcanzar el límite de fallos y cómo recuperar al volver a foreground. Preservar gapless y audio válido.
- Referencia: [streams de Monochrome](https://github.com/monochrome-music/mobile/blob/aa49530b0015c20bbb5e40cf898dddfa714aa53d/core/src/streams.rs#L380-L456) (cache por identidad/calidad, caducidad, reintentos acotados y exclusión de proveedor fallido).
- Criterio: simulaciones de proveedor lento, no responde, error transitorio, cancelación, deadline, cambio de app y cola agotada; captura física de radio en background sin espera indefinida ni stop inesperado por una carrera. Cerrar RADIO-STALL-05 sólo tras aclarar causa y reproducir/validar la recuperación.

### R4 — Artistas, discografía y lanzamientos
**#173 SUCCESS (25/25), reconciliación pendiente.** Deezer devolvió un único artista 81764332 y dos ediciones de JACKBOYS 2; original 2019 omitido en esa respuesta. Investigación de IDs exactos pendiente, sin fusionar perfiles ni inventar disponibilidad.
- Auditar DeezerDetailComposition, paginación, categorías álbum/EP/single/compilación, créditos múltiples y destinos desde canciones. Reutilizar datos exactos de catálogo y MusicBrainz como enriquecimiento corroborado cuando sea necesario; nunca fusionar homónimos por nombre solamente.
- Separar identidad de artista, lanzamiento/edición y grabación. Reconciliar IDs de artista sólo con evidencia verificable, mantener IDs originales y ediciones distintas, sin reglas especiales para JACKBOYS.
- Referencia: [catalog.rs](https://github.com/monochrome-music/mobile/blob/aa49530b0015c20bbb5e40cf898dddfa714aa53d/core/src/catalog.rs#L90-L148) y [pages.rs](https://github.com/monochrome-music/mobile/blob/aa49530b0015c20bbb5e40cf898dddfa714aa53d/core/src/pages.rs#L445-L480). El cliente organiza discografía y amplía pistas; parte de un backend unificado. No prueba de fusión automática robusta de artistas.
- Criterio: JACKBOYS 2019 y JACKBOYS 2 localizables desde el artista correcto en sus respectivas categorías/ediciones; navegación coherente desde Search/Home/NowPlaying. Fixtures de homónimos, colaboraciones, perfiles con alias, compilaciones y paginación; no duplicación ni mezcla incorrecta.

### R5 — Matching y handoff de audio (JACKBOYS y salsa)
**Diagnóstico inicial y experimento autorizado:** cobertura fija +14 IDs, handoff High y probe exacto #174 pendientes. Comparación offline 50/40/10 de importación Monochrome frente a filtros actuales y variante guardada; no activar automáticamente hasta revisar falsos positivos/negativos. No IPA.
- Recopilar evidencia específica de las siete pistas JACKBOYS y seis salsa, incluidas respuestas de metadatos acotadas/sanitizadas, resultado de verificación, disponibilidad del carrier y etapa de entrega al reproductor. La captura actual sólo cubre Dracula en esa sesión; extender selección diagnóstica limitada sin registrar URLs, tokens o audio. No repetir PM04–PM13 ya validados salvo regresión pertinente.
- Distinguir recuperación de candidatos, compatibilidad de grabación, edición y disponibilidad real del stream. Usar ISRC corroborado, todos los créditos, título, duración, versiones y contexto de álbum; distinguir ausencia de evidencia de contradicción. No aceptar remixes, covers, clean/live incorrectos ni una falsa equivalencia por nombre.
- Referencia: [playlist_io.rs](https://github.com/monochrome-music/mobile/blob/aa49530b0015c20bbb5e40cf898dddfa714aa53d/core/src/playlist_io.rs#L380-L512) normalización, señales múltiples, enriquecimiento; no copiar 50/40/10 ni ISRC absoluto de importación como policy de playback.
- Identificar por qué los addons devuelven `verified` sin llegar al audio; corregir únicamente defecto demostrado, no asumir inexistencia de audio ni forzar fuente arbitraria. Mantener tres proveedores existentes y metadatos Deezer.
- Criterio: corpus real y negativos de grabaciones distintas, replays de IDs afectados, trazas de resultado por etapa y prueba física de cada caso. Si ninguna fuente legítima está disponible, fallo claro y recuperación controlada (no inventar audio). Cerrar JACKBOYS-04 y RADIO-MATCH-06 con evidencia, no mera CI verde.

### R6 — Fallbacks, caché y precarga
- Validar la política vigente: Lossless (CD/HiFi; Hi-Res separado según configuración) → AAC 320 → mejor calidad disponible permitida; no tratar calidades como equivalentes ni ocultar calidad real. High debe utilizar sus reglas existentes. No cambiar configuración de usuario, descargas ni proveedor.
- Auditar caché por ID/versión/calidad, TTL/caducidad de carrier, negativos vs fallos transitorios, deduplicación de trabajo, promoción de preload a foreground y aislamiento de generaciones. Evitar carreras de cancelación, duplicación de requests y reutilización de resultados incorrectos.
- Referencia: streams.rs y PlayerEngine.swift de Monochrome, conservación de identidad/cache y guard de selección para precarga. No introducir servidor, capa paralela ni cambios al motor/gapless.
- Criterio: regresiones actuales de calidad y fallback; fixtures de fuente rechazada, siguiente calidad, expiración, cancelación, preload→play y descarga, sin aumentar el presupuesto de búsquedas sin evidencia.

### R7 — Validación integral y cierre
- Cada bloque corre sólo CI relevante/fixtures que cubren el código real; no repetir laboratorios cerrados sin razón. Actualizar checkpoint al cerrar cada bloque; no considerar los bugs cerrados hasta prueba física.
- Una revisión consolidada, una compilación/enlace iOS sin IPA, verificar no regresiones anteriores QA-001–007 y PM-01B, no tocar ApoloEngine/ApoloFF.
- Una sola IPA cuando Mosa la autorice expresamente. Pruebas iPhone: todas las entradas, transición Dracula/Kids, JACKBOYS 7 pistas y ambos lanzamientos, radio salsa prolongada en background, saltos/retrocesos, calidad/fallback, gapless, descargas y biblioteca, exportar logs. Medir tiempo a primer audio (incluyendo percentiles cuando haya suficientes muestras), errores de resolución, fuentes verificadas vs audio iniciado y recuperación. Si algún caso no es reproducible, documentar qué falta, sin declarar éxito.
- Si hay regresiones, corregir únicamente confirmadas, consolidar y solicitar autorización antes de otra IPA. Merge a producción/main sólo con autorización y QA cerrada.

**Restricciones:** no rediseño visual, nuevas fuentes, nueva configuración, servicios externos, permisos/bypass, refactor amplio, modificaciones de engine/FFmpeg ni otra IPA sin autorización. Preferir cambios pequeños en rutas existentes y un solo modelo lógico de identidad, no construir sistemas redundantes.

## Cierre — historial anterior a la ronda activa
1. **Integración del catálogo:** UI nativa, catálogo e identidad canónica ya desarrollados. #120/#122 validaron builds previos; #123–#142 son evidencia histórica, no validación de esta limpieza.
2. **Simplificación solicitada:** retirada de configuración manual, handoff propietario/aislado, transferencia previa completa como requisito, resolutores duplicados y build especial. La canción de Deezer conserva su ID y pasa por los resolutores y reproductor existentes.
3. **Validación — COMPLETA:** [#145 SUCCESS](https://github.com/Mosas123/Apollo/actions/runs/49638355596), commit `850f2c31`: parser/auditorías, matching/identidad/calidad y persistencia GRDB en verde; compilación/enlace iOS sin IPA en verde. #144 falló por entradas obsoletas del laboratorio; corregido en #145. No repetir compilaciones ni laboratorios completados.
4. **Una IPA normal — autorizada:** Nightly [#1142](https://github.com/Mosas123/Apollo/actions/runs/49644641311) falló antes de compilar; corregida la comprobación estática de SponsorBlock. Nightly [#1143](https://github.com/Mosas123/Apollo/actions/runs/49646808147) SUCCESS y probada en iPhone. Seis reportes QA-001–006 registrados en checkpoint. Prueba física: reproducción real ApolloTube/Jio/addons, CD/HiFi/Hi-Res, cola/seek, pistas que se saltaban, descargas y biblioteca. El hecho de que compile no demuestra que suene.
5. **Corrección de los seis QA y QA-007 — autorizada:** investigar logs y vídeos, corregir únicamente los defectos confirmados y candidatos de causa respaldados por código. Una revisión consolidada, CI existente sin IPA; luego una sola IPA cuando Mosa autorice. CI #146 verde para los seis primeros fixes; QA-007 añade la corrección focalizada del fallback Lossless → AAC 320 (addon/JioSaavn) → mejor audio disponible ApolloTube, sin cambiar descargas. Validar los siete casos físicamente antes de cerrarlos.
6. **Cerrar** con la evidencia del iPhone. No reabrir los laboratorios de motor ni introducir cambios de alcance.

Estado actual: 1–4 completados para la revisión de #1143; paso 5 en curso. QA-001–006 CI #146 verde; QA-007 y validación física de la ronda pendiente. No se considera cerrado el playback físico ni se autoriza otra IPA todavía.

## Backlog posterior al merge de Deezer a main — autorizado para planificación, no para ejecución actual

### PM-01 — Auditoría y robustecimiento del matching de grabaciones (todos los proveedores existentes)
**Inicio:** únicamente después de cerrar la integración de Deezer, validar QA-001–007 y confirmar el merge de `deezer-new-way` a `main`. No ampliar la ronda de siete fixes ni generar otra IPA por este backlog sin autorización.

Objetivo: resolver de forma consistente las diferencias de identificación entre catálogos y fuentes de audio, sin sustituir una grabación por otra. Reutilizar el matching, las políticas de identidad y los resolutores existentes de ApolloTube, JioSaavn y addons; Deezer conserva la identidad canónica. No modificar ApoloEngine, ApoloFF, gapless, UI, configuración de fuentes ni política de calidad.

- [ ] Inventariar todos los puntos de matching (reproducción, cola, reintentos, búsqueda de carriers, precarga y descargas) y las reglas actuales de identidad/versiones; identificar divergencias y duplicaciones antes de editar.
- [ ] Auditar normalización Unicode, mayúsculas, diacríticos, puntuación, espacios, símbolos y etiquetas de publicación. Conservar los elementos que cambian la identidad de la canción; no asumir igualdad solo por título normalizado.
- [ ] Reconocer créditos equivalentes (with, feat., ft., featuring, créditos separados, orden de colaboradores) y verificar artista principal y colaboradores; distinguir versiones solistas, invitados incorrectos y homónimos.
- [ ] Diferenciar la misma grabación publicada en single, álbum, deluxe o recopilación de variantes realmente distintas. Evaluar ISRC, créditos, álbum, duración y metadatos de versión; el ISRC no debe invalidar contradicciones de evidencia sin investigación.
- [ ] Identificar y preservar variantes de grabación: original/remaster, explicit/clean, live/studio, acoustic, remix, edit (radio/extended), instrumental, karaoke, covers, sped-up/slowed y otras etiquetas encontradas durante la auditoría. No cambiar de versión ni reducir calidad silenciosamente; ante evidencia insuficiente o ambigua, rechazar el candidato o mantener la selección sin inventar equivalencia.
- [ ] Construir y probar casos positivos/negativos y de ambigüedad, con metadatos incompletos/conflictivos y proveedores distintos. Incluir Dracula (with JENNIE), casos conocidos de saltos, búsquedas bilingües y collabs; comprobar identidad canónica, selección de calidad, reintentos, reproducción, cola, precarga y descargas.
- [ ] Consolidar la corrección en una sola revisión/commit cuando esté lista, correr las pruebas existentes y regresiones nuevas, validar compilación y confirmar en iPhone con una IPA autorizada. Medir falsos positivos/negativos en los fixtures; no declarar cobertura universal ni cierre físico sin evidencia.

Estimación preliminar (no compromiso): auditoría 1–2 h, matching 2–4 h, regresiones 2–3 h, integración/compilación 1 h; total 6–10 h de trabajo técnico, más CI y pruebas físicas. Revisar el alcance y la estimación tras la auditoría. Estado: **PENDIENTE POST-MERGE, sin cambios de código.**

### PM-01B/R5 — experimento de matching sencillo autorizado (rama de diagnóstico)
- #175 verde; fórmula pura descartada para reproducción por falsos positivos; protegida recupera 5 positivos netos globales, pero no mejora los 35 pares capturados y aumenta los desconocidos. No reemplazar matcher completo.
- En curso: comparar fallback protegido solamente si no hay coincidencia de base, título normalizado idéntico, duración ±3 s; conservar candidatos y selección de referencia, informar ambigüedad y deriva. Laboratorio sin IPA ni activación de producción. Pendientes: evidencia exacta R4/#174, revisión de resultados, decisión de integración focalizada y validación física autorizada.

### R5 centralizado — autorización 2026-12-16
- [x] R5.1 Inventario de candidatos Eclipse/addons, JioSaavn y ApolloTube; mantener sus búsquedas intactas.
- [x] R5.2 Decisión canónica de identidad y ranking compartida por los tres adaptadores reales.
- [x] R5.3 Álbum como indicio, no veto con duración conocida; preservar versiones, créditos, código válido y seguridad de audio.
- [x] R5.4 Sustituir decisiones/ranking duplicados de identidad en estos adaptadores; conservar calidad, disponibilidad, presupuestos y rutas legacy.
- [ ] R5.5 CI de corpus de 130 pares + suites de adaptadores + compilación iOS sin IPA; revisar deriva y falsos positivos/negativos antes de prueba física.
- [ ] Validación física autorizada posterior (Drácula, JACKBOYS 2019, salsa, Home, reproducción/precarga/descargas); no IPA en esta ronda.
- R4 evidencia #174: Deezer usa IDs distintos 249619382 (2019) y 81764332 (2025). Resolver discografía por evidencia, no alias por nombre; fuera de esta revisión R5.

### R5.5 CI #177 — resultado parcial
- [x] Corpus centralizado 130 pares y 27 controles de release/proveedor; Jio 18 y carrier handoff verdes.
- [x] QA007 laboratorio de fallback: firma corregida; PM13/PM11 y captura en verde en #178.
- [ ] Compilación iOS consolidada (la de #177 no se ejecutó) y prueba física; no se autoriza IPA.

### Requisito previo a la próxima IPA
- [x] Fijar ApoloEngine a 6b6a77a79dac85a7d70b2078b8c4bd801192c913 (PR #398; SHA verificado y corregido de 42 a 40 caracteres). ApoloFFmpeg sin cambios.
- [ ] Compilar Apollo con ese pin exacto (sin IPA); después, autorización explícita y prueba física.

- #179 compile error isolated to missing Combine import in PlaybackManager; corrected without changing playback policy. #180 compile canceled; latest pin still requires successful compile-only validation.

### Próxima beta — autorización confirmada
- [x] #181 compilación iOS con pin exacto de ApoloEngine y captura en verde.
- [x] Una sola IPA diagnóstica autorizada por Mosa, sin cambios de código desde #181.
- [ ] Artifact verificado / instalar y probar reproducción física; precarga de audio Deezer diferida.

- #182 cancelada sin artefacto; segundo intento omitió IPA por protección. Mosa autoriza un nuevo push de empaquetado único, sin cambiar código ni pin.

- #183 no generó IPA. Empaquetado directo limitado estrictamente al árbol de código verificado en #181; conserva guard de un intento, comprobación de pin y artefacto. 

### R5 — beta de ISRC flexible (16 dic 2026)
- [x] Relajar desacuerdo ISRC entre series de asignación distintas (prefijo de 7 caracteres), solo con título normalizado igual, ambas duraciones positivas con diferencia ≤2 s y controles completos de créditos/versión. Mismo prefijo con serial distinto sigue rechazado por contraejemplos conocidos.
- [x] Orden de preferencia: ISRC igual > ausente/inválido > contradictorio elegible; ranking y deduplicación respetanlo. Sin exigir mismo álbum ni cambiar búsquedas, calidad, motor o precarga.
- [ ] Preflight corpus 130 + pruebas Jio, addons, carrier/fallback; una sola IPA autorizada, con preflight en el mismo job antes de empaquetar.
- [ ] Validar físicamente CARTAGENA, Drácula, JACKBOYS y salsa. No confirmar audio solo por elegibilidad de metadatos.

### Radio nativa Deezer — reemplazo del fallback (16 dic 2026)
- [x] Evidencia beta #185: la estación de Dame Hombro (ID 4336396762) cayó en búsqueda por título y artista; Kids repitió la ruta. API pública verificada en vivo: /artist/11020536/radio?limit=20 devuelve 20 recomendaciones de Bulin 47 y artistas afines.
- [x] Usar radio Deezer como fuente principal de metadatos; top y relacionados independientes, respetar IDs y créditos del proveedor, sin exigir éxito de detalle de artista.
- [x] Conservar Radio V2, personalización, energía/género, ListenBrainz y expansión; eliminar búsquedas por título como fallback de descubrimiento. Fallback de artistas confirmados: top por ID; si no hay evidencia, cola corta/vacía, no recomendaciones inventadas.
- [x] Filtrar repeticiones del seed y reuploads evidentes; deduplicar por ID y título/artista; no vetar remixes de canciones distintas solo por su versión. Añadir RADIO_SOURCES/RADIO_NATIVE_ACCEPT/RADIO_PICK para diagnóstico.
- [ ] Preflight offline de rutas, fallos parciales, proyección, Radio V2, corpus/regresiones de audio; una IPA autorizada, un solo push al terminar.
- [ ] Prueba real en iPhone: Dame Hombro, Kids, cambio de radio, cola inicial y refills; no confundir metadatos sugeridos con audio verificado.
- ISRC exclusivamente en ranking sigue pendiente de una revisión independiente; no cambia en esta ronda Radio.

### Radio exclusivamente Deezer — aislamiento temporal
- [x] #186 cancelada por Mosa, cero artefactos. Sustituirla por una sola IPA de la rama de diagnóstico.
- [x] Retirar ruta de co-listening YouTube de Radio, su llamada, control y cliente específico. ApolloTube como fuente de audio permanece intacto.
- [x] Suspender ListenBrainz como fuente de candidatos; únicamente radio/top/related/álbum de Deezer. Mantener Radio V2, perfil de género/energía y memoria local, sin fuentes externas capaces de introducir canciones.
- [x] Guardas canónicas de ID Deezer en builder y sesión; eliminar el fallback de búsquedas de canciones. Mantener historial para futura reintroducción autorizada.
- [ ] Preflight de fuentes y controles de identidad, regresiones R5 y una IPA única.
- [ ] Prueba física de la nueva Radio aislada; la recomendación de Deezer no constituye prueba de disponibilidad de audio.


## 2026-12-16 — R6.1: preservar fallback y metadatos (beta #187)
- Mosa autoriza comenzar fixes tras investigar el log 19:15–19:21. 68 eventos losslessMiss, 42 highSource JioSaavn, 23 HTTP 429; eventos repetidos, no canciones únicas. Cambio manual Lossless→High confirmado; no atribuir esa cancelación automáticamente al proveedor. Amor A La Mexicana precargada antes del intento siguiente.
- Corregir pérdida de SongItem en la ruta FLAC canónica fuera de queue y conservar resultado fallback completado por hasta 90 s, limitado por expiración anunciada, sin renovar edad en hits. Contexto de configuración/calidad/sesión y evidencia de metadatos en clave; FLAC válido conserva prioridad; descargas no reutilizan fallback online. Reintento explícito invalida la entrada de esa canción. No cambiar búsquedas Eclipse, Jio, ApolloTube, Radio, UI ni motor.
- Ampliar laboratorio QA007 con metadata, reuso, expiración, aislamiento de calidad y FLAC tardío. No hay toolchain Swift en entorno local; CI/macOS y prueba física aún pendientes. No solicitar IPA en esta fase.
- R6.2 pendiente: medir concurrencia y solicitudes 429, revisar límites y prioridad, evitar duplicaciones sin alterar contrato del motor. R6.3 pendiente: capturas PM01 individuales para reevaluar ISRC (incluido control H13), conservar variantes verificadas, calidad declarada vs observada. No relajar vetos ambiguos hasta medir falsos positivos; no declarar cerrado R5/R6.


## 2026-12-16 — R6.2: propietario de precarga y presión 429
- #188 (49942647274) PM-01B y PM-11 SUCCESS: laboratorio ampliado R6.1 y regresiones de selección/calidad, sin IPA ni compilación completa. Log ampliado #187 confirma 40 HTTP 429 acumulados (17 adicionales), 9 noVerifiedSource (6 adicionales), 51 highSource Jio (9 adicionales). Todo Tiene Su Lugar (88374145), Tú Y Yo Somos Uno Mismo (978430292), La Vida Que Va (99978438) incidentes adicionales; no equivalen a 40 fallos únicos ni prueban causalidad individual. Timings high también afectados.
- Home/Search warm canónico ya no ejecuta cascada FLAC/AAC/YouTube; conserva Jio warm permitido por ajustes, no cambia método de búsqueda. NowPlaying conserva preload de próximas dos pistas y Gapless sigue usando el mismo resolver; observador legacy no repite precarga canónica. Priority background para ambos consumidores, urgente para playback; tap promueve FLAC pendiente registrado. No se desactiva prefetch de queue ni se modifica motor. Deadline global se conserva hasta medición física.
- HTTP 429 en /stream registra cooldown independiente por instalación, delta Retry-After o HTTP-date (1 s–24 h, default 20 s); nuevo request en gate se aplaza sin red ni retry, success concurrente no borra throttle. No bypass por fallback de todos los addons en cooldown, ni cambios de endpoint/query. Otros proveedores quedan disponibles. Los requests ya en vuelo pueden responder 429 y no se cancelan globalmente. Nuevo evento rate_limit_deferred no cuenta como HTTP 429 recibido.
- Añadir pruebas aisladas de cooldown por instalación, expiración, success tardío, parse de header; QA007 prueba background priority y rutas prefetch. No cambiar límites de búsqueda, ISRC/matching, calidad o UI en este lote. R6.3 pendiente: candidatos individuales PM01, ranking y dedup, casos de nuevos incidentes y bitrate real. CI pendiente; una IPA solo tras validación consolidada.


### R6.3 — selección de candidatos y señales ISRC (2026-12-16)
- R6.2 #189: PM-01B y PM-11 en verde; no IPA. Base `72d36c19232ddc8631fab05766cd0a37da1e27b8`.
- El ranking canónico prioriza título literal y cercanía temporal; ISRC válido coincidente/ausente/discrepante desempata, seguido por álbum. Las comprobaciones independientes se ejecutan antes del conflicto de código; se conserva el veto H13 (misma serie, distinto serial) y el límite de ±2 s para series distintas. No se afirma que los 97 rechazos sean equivalencias reales: falta captura de filas y evidencia independiente.
- Jio: código contradictorio o inválido ya descartado por parser pasa como ausente; conflicto de créditos/álbum sigue rechazado. Addons: conservar IDs alternativos ya verificados sin ampliar presupuesto de resolución; caché canónica v6. Búsquedas de Eclipse/Jio/ApolloTube intactas.
- Pruebas: corpus 130, guardas de identidad, orden de candidatos Jio y deduplicación real de addons. CI pendiente. No se modifica UI, radio, main, motor ni prefetch; no IPA. Queda prueba física de calidad/fallback y capturas individuales de los incidentes antes de cerrar R6.


### R6.3 — CI #190 SUCCESS; validación final de integración
- Run 49949497350, SHA `2cb1c4c5675200520be3f1f9f5d8831cebbabf86`: cuatro jobs ejecutados, todos SUCCESS. R5_CORPUS: 130 pares, 27 controles de release/proveedor, 11 controles ISRC; PM13 Jio 22, PM11 26 y replay de 26 filas addon (7 nuevas elegibles respecto a baseline), QA007 fallback y rate limit PASS. No prueba de audio real.
- CENTRAL_PLAYBACK: fixtures 36/36 positivos aceptados, 32/33 negativos rechazados; capturados 8/12 positivos y 13/13 negativos rechazados; públicos 5/10 positivos y 6/6 negativos rechazados. El falso positivo sintético preexistente ambiguous-identical:1 no fue ganador de ningún escenario (selección: 35 same, 0 different, 5 unknown, 13 none). No se afirma precisión perfecta ni disponibilidad real de stream; no se añadió un falso positivo conocido respecto a baseline.
- R6.4: compilar y enlazar una vez el conjunto integrado R6.1–R6.3, con PM01, sin IPA. Pin ApoloEngine verificado en pbxproj: 6b6a77a7a79dac85a7d70b2078b8c4bd801192c913. Sin cambios de código de producción. Si verde, pedir autorización para una sola IPA y validación física de fallbacks, radio, incidentes y nuevo log/captura.


### R6.4 — compilación consolidada #191 SUCCESS
- Run 49949952753, SHA `850b4c58682f8db7895795afe0c16c867448ab77`: PM-01B capture y compilación iOS SUCCESS. Logs confirman PM01_CAPTURE_LINKED_BINARY_PASS, APOLLO_INTEGRATION_COMPILE_PASS y PM01B_INTEGRATION_COMPILE_PASS; cero artifacts, no IPA. Pin ApoloEngine 6b6a77a7a79dac85a7d70b2078b8c4bd801192c913 verificado en preflight.
- R6.1–R6.4 validados en CI; pendiente autorización expresa de Mosa para una IPA diagnóstica y validación física. No prometer corrección de reproducción sin evidencia del iPhone. Revisar Home, transiciones, pérdida de FLAC y fallback, 429, radio exclusivamente Deezer, incidentes de matching y captura PM01.


### R6 — autorización beta diagnóstica
- Mosa autoriza expresamente una única IPA tras #191 SUCCESS. Reutilizar workflow con preflight R5/Jio/addons y guard exacto de código respecto a #191. Sin cambios de producción, motor, ApoloFF ni main. Una tentativa, artifact diagnóstico único; verificar checksum e integridad antes de entregar. Prueba física sigue pendiente.


## R7.1 — diagnósticos ampliados (2026-12-16)
- Evidencia beta #192: LUX/Porcelana (3640140922) saltada; 6 noVerifiedSource (incluye reintentos y precarga), 160 rechazos quality en filas de addons, 0 HTTP 429, 0 ISRC; muestra High, no prueba Lossless. PM01 (5) solo 9 eventos Drácula por cohorte fija; no evidencia de filas Porcelana. No asumir causalidad a partir de contadores. Otros incidentes nuevos (3640140942, 3640140952) en precarga.
- Sustituir la cohorte cerrada por cualquier ID canónico Deezer track numérico positivo; exigir formato y acotar tamaño. Captura local PM01_CAPTURE solamente; conservar máximo 1000 eventos, 2 MB, 24 filas/evento, 2000 alias, filtros de secretos. Al alcanzar el cap, exportar antes del próximo proceso; no implica captura indefinida.
- Jio exporta créditos primary + featured en raw y atomicCredits/álbum/duración/conflictos del parser en parsed. Addons exporta indicadores Hi-Res/Atmos/AtmosOnly crudos y proyectados; separar identidad de filtro de calidad, registrar calidad solicitada y oferta parseada (tier, bitrate, bits, frecuencia, cifrado), incluida oferta Stremio filtrada internamente. Oferta declarada no equivale a audio decodificado; si cliente retorna nil no hay datos de audio para resolver. Campos aditivos, sin URL, credenciales ni peticiones adicionales. Sin cambios del matcher ni resolución en builds normales.
- R7.2 investigar filtros quality de addons (identidad verificada vs oferta real); R7.3 corregir y validar cascade Lossless→High→alternativas; R7.4 duplicaciones/cancelaciones Jio; R7.5 regresiones matching/ISRC/versiones/créditos; R7.6 CI consolidada y una IPA autorizada; R7.7 prueba iPhone. No tocar UI, main, ApoloEngine ni ApoloFF; no IPA ahora. CI de R7.1 pendiente.


### R7.2 — auditoría de calidad en addons
- #193 (49960978189, SHA 4870f2d0a8492df853313b90377dda68f094aed5) PM01 capture safety SUCCESS, sin IPA; integración iOS completa de diagnóstico pendiente para R7.6.
- R7.2 hallazgos confirmados por lectura: `AddonSearchQualityHint.item()` consulta el modo persistente de SettingsStore, no la fase actual del resolver. `bestLossyMatch` solicita .high en /stream, pero `candidates` reutiliza search sin contexto de fase: cuando el modo permanece Lossless/HiRes/MAX, /search sigue enviando lossless/hires/max. El caché de búsqueda usa URL completa (por tanto el hint diferencia keys); el índice de álbum no solicita tier y aplica filtros al recuperar.
- `candidates` y `filterAlbumTracks` rechazan isHiRes o isAtmosOnly antes de identidad independiente; los 160 eventos quality no prueban 160 grabaciones correctas. La ruta /resolve verifica identidad y solicita el tier sin ese veto previo: inconsistencia. `acceptsHighFallback` verifica oferta declarada High no cifrada y excluye FLAC/HiRes/Atmos; Standard queda fuera de este fallback de addons. No desactivar límites del usuario ni afirmar que una etiqueta demuestra formato decodificado.
- Laboratorio R7.2 extrae predicados reales de búsqueda/álbum, verified, hint y política de streams. Fixtures controlados reproducen un candidato verificado descartado antes de pedir audio y un supuesto AAC 320 permitido; comparan High frente al hint Lossless/HiRes/Max. No red, no playback, no demostración de que Porcelana tenga audio AAC. La captura #192 no incluye su metadata. CI pendiente.
- R7.3 propuesto: trasladar contexto explícito de tier a búsqueda automática canónica (mantener query/fórmula de Eclipse, Jio, ApolloTube); separar identidad de banderas de edición y respetar control final de calidad, sin ampliar presupuestos ni saltar cooldown. R7.4 duplicaciones Jio; R7.5 regresiones; R7.6 CI + una IPA autorizada; R7.7 pruebas físicas. No cambios de código de producción en R7.2.


### R7.3 — selección de calidad por intento
- #194 (49961601987, SHA 1a331a3c1d7ec4a57c6f202be6615f07c8506626) captura y R7 baseline SUCCESS: 16 controles reales reproducen veto previo en búsqueda/álbum y discrepancia hint/stream. No evidencia de audio Porcelana.
- Búsqueda automática canónica recibe tier explícito: fallback High siempre envía quality=high aunque el ajuste permanezca Lossless/HiRes/MAX; ruta FLAC deriva tier de la política real (CD, HiRes, MAX). Cache de búsqueda conserva clave por URL y tier. No se cambian términos, endpoints, método de búsqueda Stremio/Jio/ApolloTube, ni búsqueda de addons desde UI.
- Unificar filtro de búsqueda y álbum/cache: para IDs canónicos, identidad independiente decide elegibilidad; indicadores HiRes/AtmosOnly son pistas de ranking, no vetos previos. Priorizar edición compatible cuando identidad empata. Si cache de álbum solo contiene coincidencias con banderas incompatibles, conservarlas como reserva y consultar los términos de búsqueda existentes; no repetir GET de álbum cacheado. Legacy conserva gates. Control final real de oferta (stream policy; cifrado, calidad solicitada, opt-ins) permanece obligatorio; High no consume FLAC/Atmos/HiRes ni Standard de addons. Cascada existente conserva FLAC antes de carrera High/Jio y ApolloTube posterior. Sin elevar presupuestos de /stream ni alterar cooldown.
- Laboratorio R7 actualizado de reproducción de fallo a regresiones de fix, extracción de filtros y ranking reales; verificar también QA007 fallback, PM11 y suite política. No prometer disponibilidad física: aún falta Porcelana y prueba Lossless. No UI, main, motores, radio ni IPA. CI pendiente. R7.4 investigar repetición/cancelaciones de Jio.


### R7.4 — compartir resolución Jio y frenar warm duplicado
- #195 (49962275614, SHA 2452616405ebc06dd1fe6a7b9834ef7904805b28) captura, R7 calidad y PM11 SUCCESS; incluye regresiones fallback/calidad. No IPA. R7.3 validado en laboratorios, no física.
- #192: 47 eventos jioSearch, 18 failed (PM01 de Drácula muestra 4 cancelaciones), 6 noVerifiedSource globales. Home inicia warm en .task, refresh y cambios de catalogCacheSignature, Search también calienta; PlaybackManager solo reutilizaba resultado Jio final por ID, no peticiones en curso. No atribuir cada failed a HTTP o a Home sin trazas.
- Jio canónico utiliza instancia de SharedPlaybackResolution (misma implementación existente), clave con ID y evidencia title/artists/version/duration/ISRC/explicit/album. Home/Search, cola, gapless y playback comparten worker; cada consumidor mantiene cancelación y plazo 20 s. Caché Jio canónico de éxitos separado (40 entradas, TTL existente hasta 300 s) con clave de metadata, sin caché negativo de playback; segundo chequeo en worker. Evitar bypass del cache por ID legacy en resolveLossyBest. Warm visible solamente: ventana monotónica 5 s, 40 claves; no impide reintentos de reproducción o cola. Retry explícito invalida solo el prefijo del track, cancela consumidores existentes y borra cachés; vencimiento al foreground incluye Jio registry. No modificar UI ni desactivar prefetch.
- Cuerpo de búsqueda, ranking, intentos de carriers y URL de Jio permanecen iguales; no cambiar JioSaavnClient, addons, ApolloTube, motores ni main. Laboratorio extrae métodos reales y registry; transporte controlado verifica una operación compartida, cancelación aislada, cache/TTL/metadata, retry, warm cap y no miss negativo. CI pendiente; prueba física con captura PM01 pendiente. R7.5 revisar matching/ISRC/versión/créditos y regresiones; R7.6 compilación integrada + autorización IPA.


### R7.5 — regresión integral offline del matcher y fallbacks
- #196 (49963647583, SHA `953346868a65ae116178ad87c329da073fad04b6`) PM01 capture y R7 Jio SUCCESS; logs confirman cuatro controles de coalescing/cache/cancelación/retry y QA007. R7.4 validado con transporte simulado, no iPhone.
- Reutilizar en una sola ejecución los jobs R5 corpus 130 (79 fixtures, 35 capturados, 16 holdout), PM13 Jio parser y handoff, PM11 addon corroboración, R7 calidad y R7 coalescing, y capture safety. Los vetos de versión, créditos, ISRC H13, video y duración siguen cubiertos; ISRC es señal de ranking salvo conflicto corroborado. Convertir la selección de una grabación etiquetada `different` en fallo explícito del corpus central, sin exigir mismo álbum ni cambiar la política.
- Adaptar el laboratorio QA de Jio al wrapper/registry/cache productivos R7.4: conservar prueba de segundo candidato cuando falla el primero y límite de dos carriers, sumar segundo término si el primero no contiene candidato elegible, hit de caché sin red, rechazo de ID incongruente y ruta legacy. Transporte simulado, no se alteran las consultas ni selección productiva.
- Sin cambios en código de producción, UI, main, ApoloEngine, ApoloFF, radio ni prefetch; no IPA. No hay metadata capturada de Porcelana por límite de cohorte de #192, ni prueba de disponibilidad de audio real. El falso positivo sintético ambiguous-identical:1 conocido no debe convertirse en ganador. CI pendiente. Si verde, R7.6 compilar y enlazar diagnóstico una vez sin IPA; después solicitar autorización para una sola IPA; R7.7 prueba física y log/PM01.

- #197 (49966861708, SHA `e48020e250e8e659c2f3feb26b305b44759094af`): 5/6 jobs SUCCESS; corpus central 130, 27 controles cross-release/proveedor, 11 ISRC; selección 35 same, 0 different, 5 unknown, 13 none. PM13 parser 22 y handoff + QA007 PASS; su job falla al compilar el laboratorio Jio por redefinir MusicPlaybackIdentity (ya declarado en MusicCatalog.swift). Eliminar únicamente el stub redundante, usar identidad real y comprobar exclusiones externas/legacy sin red; repetir PM13 (y capture automático). No cambios productivos, no compilación iOS ni IPA hasta que pase.


### R7.6 — compilación consolidada de diagnóstico (sin IPA)
- #198 (49967635951, SHA `5359d430d104853a4494b8b2506204176e3e33c1`): PM13 Jio y PM01 capture SUCCESS. Logs: PM13_JIO_INTEGRATION_PASS checks=22, QA007_CATALOGUE_AUDIO_FALLBACK_PASS, CATALOGUE_JIO_RETRY_PASS (canonical retry, alternate query, cache, identity guard, legacy), PM13_AB_CONTROL_PASS checks=3. Con #197, todos los laboratorios R7.5 pasaron sobre la misma producción; el único fallo anterior fue el stub duplicado del laboratorio, corregido sin alterar app.
- Lanzar una sola compilación/enlace iOS con PM01_CAPTURE mediante workflow existente `[pm01b-compile]` (APOLLO_COMPILE_ONLY=1), sin IPA, artefactos ni cambios funcionales. Pin ApoloEngine confirmado en project.pbxproj: `6b6a77a7a79dac85a7d70b2078b8c4bd801192c913`; sin tocar ApoloFF, main, UI, proveedores ni motores. Exigir PM01_CAPTURE_LINKED_BINARY_PASS, APOLLO_INTEGRATION_COMPILE_PASS y PM01B_INTEGRATION_COMPILE_PASS.
- R7.6 pendiente CI; si verde solicitar autorización explícita para una sola IPA del código validado. R7.7 prueba iPhone: calidad Lossless/CD/HiFi, HiRes, High y fallback real hasta ApolloTube, Porcelana/LUX, Jackboys, Drácula, Home/cola, radio Deezer; analizar log y PM01 sin confundir metadata con audio real.


- R7.6 #199 (49967892502, SHA `a5743375401d4c2be1f1861875e4422c2f5db43d`): PM01 capture y compilación iOS diagnóstica SUCCESS. Logs verificados: PM01_CAPTURE_LINKED_BINARY_PASS, APOLLO_INTEGRATION_COMPILE_PASS, PM01B_INTEGRATION_COMPILE_PASS. Pin ApoloEngine exacto 6b6a77a7a79dac85a7d70b2078b8c4bd801192c913 confirmado en preflight; cero artifacts, ninguna IPA. Todos los laboratorios de R7.1–R7.5 y la compilación integrada están validados. No se ha realizado prueba de reproducción real de esta versión. Pendiente autorización expresa de Mosa para una sola IPA diagnóstica del código compilado en #199, con verificación de árbol, integridad y checksum. Luego R7.7 prueba física; no declarar cerrado R7 hasta revisar log/captura.


### R7.7 — autorización de una IPA de diagnóstico
- Mosa autoriza expresamente una única IPA para prueba física después de #199 SUCCESS. Reusar el job de empaquetado existente, habilitado únicamente en push de pm01b-diagnostics con marcadores R7 específicos y run_attempt=1. Guard comprobable contra el árbol exacto compilado en #199 (solo excepciones de workflow y dos documentos). Pin ApoloEngine exacto, PM01_CAPTURE activo, comprobar IPA unsigned, versión, binario y ZIP; checksum SHA-256 y un artefacto diagnóstico. Sin cambios de producción, UI, proveedores, motores ni main; sin más intentos automáticos. Pendiente resultado de GitHub y validación física.


- #200 (49970626701, SHA `b4954862397127d38bec6b077a91d8aafb880c3a`): capture y empaquetado SUCCESS, R7_VERIFIED_199_TREE_PASS y PM01_CAPTURE_LINKED_BINARY_PASS; PM01B_DIAGNOSTIC_IPA_PASS bytes=21575184 build=200. SHA-256 de Apollo.ipa calculado por CI: `b7a01bdac1a75002ba5b43998a67cceaff2429af814688ca508c46792ce182bf`. Único artifact Apollo-PM01B-Diagnostic-200 (17078517183), ZIP 21514156 bytes, no expirado. Validación de integridad realizada dentro de CI, no descarga binaria independiente. Autorización consumida; no más IPA. R7.7 pendiente prueba física y exportación log/pm01-capture.jsonl; conservar ajustes del usuario e identificar cualquier cambio manual de calidad. No fusionar main ni declarar cierre aún.


## R8 — raíz de las regresiones físicas #200 (2026-12-16)
- Captura (8): 589 eventos acumulativos build 200, contiene los 273 de (7); no sumar. LUX cuatro primeros audios, Porcelana fallo real; Berghain/La Perla fallos de precarga. JACKBOYS 7 selecciones, 0 PERF_FIRST_AUDIO; Highest/Gang/Gatti fallo de resolución, JACKBOYS carrier bound y dos load failed, Had Enough/Out West/What To Do cancelados por cambio manual tras rechazo de candidatos. High, no validación Lossless. No cierre R7.
- R8.1 raíz (solo laboratorio): detalle exacto #174 (49849742993, job 153622310339) de 7 pistas JACKBOYS ya incluye Sheck Wes, Quavo, Offset, Travis Scott, Young Thug, Don Toliver, Pop Smoke, Rosalía y Lil Baby con roles Main/Featured cuando corresponde. `DeezerDetailComposition.song` proyecta solo row.artist, `songForResolve` pasa el SongItem tal cual y `enrichedLookupSong` solo rellena artistas si vacío desde snapshot, no llama a DeezerRecordingEvidenceLoader. Causa confirmada por fuente y capturas. LUX tiene mismo patrón; consultar tres exact IDs vía probe acotado, no inferir si no hay respuesta.
- Corpus R8 adicional 10 pistas/39 filas únicas por metadata seleccionada, no 39 grabaciones distintas; selección según título, tiempo y código/primer artista; no etiqueta universal de ground truth ni raw privados. Reutilizar parser/evidencia y TextMatch productivos; comparar fila resumida frente al detalle #174, controles de créditos ausentes/solo/otro artista/live. Conservar corpus 130 intacto. PM01 top card Porcelana raw subtitle contiene ROSALÍA & Dougie F y 4:09, parsed artists=[]/duration desconocida: SearchParser.parseTopResult explícitamente construye artists=[]/duration=0. Jio raw/parsed duplican crédito compuesto con atomic credits en Highest/Had Enough; el compuesto solo puede deduplicarse si coincide exactamente con conjunto de créditos atestiguado, no separar nombres de bandas ni autorizar covers con créditos contaminados. TextMatch.catalogueTitleParts solo extrae guest al final: Highest feat antes de REMIX y orden invertido en Tube generan title/version; no confundir remix original con extended/named/solo.
- JACKBOYS 841897052: match addon aceptado, stream bound, primer load falla 366 ms, recovery repite upgradeCache hit y falla 138 ms, 0 audio; NowPlaying.recoverFromPlaybackFailure elimina StreamCache pero ruta canónica puede retornar upgradeResultCache, catalogueFallbackCache, canonicalJioCache o resultado en curso. No afirmar causa de fallo inicial del transport/decoder (detalle ausente). R8.4 investigar invalidación dirigida, exclusión de URL fallida en la recuperación, revisión de lifetimes y ownership; no purgar global ni cambiar motor.
- Orden: R8.1 replay + prueba pública exacta; R8.2 integrar evidencia exacta seleccionada con el loader/cache/admission existente, sin fanout de Home ni inventar créditos; proteger claves por metadata/ID y fallback cuando detalle no disponible. R8.3 normalizar los créditos/títulos en predicados canónicos y parser top card con casos reales/negativos, sin cambiar fórmulas de búsqueda Eclipse/Jio/ApolloTube, sin usar ISRC para vetar por sí solo o autorizar cualquier track. R8.4 recuperación de carrier y cache, R8.5 corpus completo e incidentes, compilación integrada, autorización de una sola IPA y prueba física. Por ahora no cambios productivos, UI, main, ApoloEngine/ApoloFF, radio, prefetch ni IPA. CI pendiente.


### R8.2 — exact selected recording evidence
- #201 root replay SUCCESS, 39 candidate rows. Detail recovered five JACKBOYS identities (GANG, HAD ENOUGH, OUT WEST, WHAT TO DO, GATTI); HIGHEST IN THE ROOM remains a version issue. Exact LUX probe 3/3 confirms Porcelana (Dougie F), Berghain (Björk, Yves Tumor), La Perla (Yahritza Y Su Esencia); replay now includes those detail payloads. The existing JACKBOYS interlude match still does not establish playback.
- R8.2: before canonical resolution, use existing exact detail loader with native catalogue cache/admission, shared cancellation-aware worker and 4s consumer deadline; fallback to selected metadata when detail unavailable. Matching-only copy, preserves original queue/UI identity, no Home detail fanout. Preserve unknowns, incorporate atomic credited performers and version. Guard canonical upgrade and Tube stream cache/in-flight metadata identity; retain provider search implementations. New offline extraction lab exercises actual enrichment, native cache and coalescing, wrong identity, unavailable detail and retry; rerun incident replay and quality routing lab. Compile and physical verification still pending; no IPA. R8.3 titles/credits and top-card parser, R8.4 carrier recovery, R8.5 full corpus/compile, then separate authorization.


### R8.3 — edition and provider credit normalization (2026-12-17)
- #202 (49980665185, c20684408e7a5f77d67e7169221b0bc9772cd4ab): capture and R8 incident evidence jobs SUCCESS. R8_CATALOGUE_EVIDENCE_PASS (shared request, cache, identity, atomic credits, error retry), QA007_CATALOGUE_AUDIO_FALLBACK_PASS. LUX detailed eligible 4/8/5, JACKBOYS 1/2/5/2/2/2 for interlude/GANG/HAD ENOUGH/OUT WEST/WHAT TO DO/GATTI; HIGHEST still 0/4. These are metadata eligibility counts, not physical playback.
- R8.3: retain a bracketed edition suffix when removing an earlier explicit feature clause; named/extended/live/unlabeled remix still distinct. Legacy collaboration query path explicitly keeps terminal-only behavior. Jio redundant joined summary accepted only when every fragment already appears as a separate expected atomic credit; no invented or missing artist. Top song card uses same performer parser and renderer duration as normal rows (actual Porcelana/Berghain subtitle fixtures). Search request formulas, quality, ISRC policy, UI and engines unchanged. R8 incident lab asserts three eligible HIGHEST rows, six HAD ENOUGH, negative controls. Run existing 130 corpus and parser tests; pending result. R8.4 directed recovery still outstanding, no IPA or full iOS compilation yet.


### R8.4 — directed carrier recovery
- #203 (49982515084, 9f77d539c4f023840df2a3632aa2022e16bd1034) SUCCESS: R8_INCIDENT_ROOT_PASS tracks=10 detailed=10; HIGHEST 3/4 detailed eligible, HAD ENOUGH 6/6, all 10 have at least one eligible metadata row; top-card parser passed; R5_CENTRAL_MATCH_LAB_PASS corpus=130/providerReleaseControls=27. Central metrics retain ambiguity (fixture ambiguous-identical:1 accepted negative; real/public 9 known positives rejected), no known wrong selected winner. Metadata eligibility != audio playback.
- R8.4 root: PlayerController.finishAudioFailure clears currentStreamURL before calling NowPlaying.stopped; previous recovery removed only canonical StreamCache, then reused cached addon URL. Retain the actual failed dispatch URL through generation/serial-guarded failure callback; use one attempt-local exclusion, no URL logging/blacklist, cancel same-recording pending resolve/Jio/addon workers, evict selected playback cache entries and exact addon stream URL (keep recent verified track metadata), bypass Tube raw carrier URL caches on recovery. Recheck ownership, preserve 30s retry budget/cooldown and existing quality/search formulas. Disallow same URL before choosing provider result, allow other verified candidates within existing bounds. No change to engine, UI, main, radio, physical test or IPA. Initial decoder/transport error not diagnosed by available evidence. Pending recovery tests, full compile/physical validation.


### R8.5 — integrated offline regression #205 SUCCESS (2026-12-17)
- [#205](https://github.com/Mosas123/Apollo/actions/runs/49985994430), SHA `71b93ceebeba112892843ba8a2d8e11324b5ccd4`: 6/6 executed jobs SUCCESS (capture, R8 incident/evidence/parser/corpus, R8 recovery, PM13 Jio, PM11 addon, R7 quality). The two preceding commits only update checkpoint and a CI comment to satisfy the workflow path filter; no app source change since #204. iOS compile and IPA jobs skipped.
- Logs verified: 10/10 incident metadata detail, 9 recovered controls, topCards=3; corpus=130, providerReleaseControls=27, ISRC controls=11; central selections 35 same/0 different/5 unknown/13 none. One known synthetic ambiguous pair accepted and nine known captured/public positive pairs rejected; not universal accuracy. PM13 checks=22, PM11 guards=26/replay rows=26, R7 quality wiring, canonical carrier recovery and shared resolution rounds=32 PASS. No audio playback or live provider availability established.
- Next: run the existing single compile-only diagnostic integration gate on this production tree (pin ApoloEngine unchanged), then review actual compile logs before requesting explicit IPA authorization. R8.3/R8.4 and R8.5 offline regressions validated; integrated compile and physical validation remain open. The original initial JACKBOYS interlude transport/decoder failure remains unidentified; #204/#205 validate retry/exclusion, not its original cause. No IPA generated or authorized.

### R8 — consolidation and deferred follow-up (2026-12-17)
- Build 219 verified iOS Release IPA and physical playback exercised; user accepted integration into main as-is. See checkpoint for successful transitions, residual JACKBOYS interlude failure and YouTube source selection limits. R8 code consolidation approved, not universal playback correctness.
- Deferred: app-wide metadata efficiency/quality investigation; known residual playback and ApolloTube physical verification; BitChord compatibility remains future backlog. No implementation or new features now.

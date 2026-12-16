# Apollo — roadmap de cierre (deezer-new-way)
2026-12-15 · Solo Apollo iOS. El checkpoint conserva la evidencia histórica.

## Alcance acordado con Mosa
- Deezer: metadatos, Home, Explore, Search global, detalles nativos.
- Audio: ApolloTube (solo audio), JioSaavn y addons instalados, usando el matching, resolutores, reproductor y descargas existentes.
- ApoloEngine es el único motor. No nuevas APIs de ApoloEngine, modificaciones de ApoloFF, MPVKit, ni experimentos de gapless.
- Conservar las opciones de calidad existentes, CD/HiFi y Hi-Res separados, biblioteca y descargas. Podcasts: investigar proveedor por separado, sin añadirlo todavía.
- No añadir configuraciones manuales de fuentes/audio, rutas paralelas, arquitectura experimental ni funciones no solicitadas.

## Cierre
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

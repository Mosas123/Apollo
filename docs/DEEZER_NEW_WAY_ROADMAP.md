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
5. **Corrección de los seis QA — autorizada:** investigar logs y vídeos, corregir únicamente los defectos confirmados y candidatos de causa respaldados por código. Una revisión consolidada, CI existente sin IPA; luego una sola IPA cuando Mosa autorice. Validar los seis casos físicamente antes de cerrarlos.
6. **Cerrar** con la evidencia del iPhone. No reabrir los laboratorios de motor ni introducir cambios de alcance.

Estado actual: 1–4 completados para la revisión de #1143; paso 5 en curso. Validación CI y física de la ronda QA pendiente. No se considera cerrado el playback físico ni se autoriza otra IPA todavía.

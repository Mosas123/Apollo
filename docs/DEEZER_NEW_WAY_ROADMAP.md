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
3. **Validación:** consolidar una sola compilación iOS sin IPA de esta limpieza. Mantener auditorías de ausencia de Spotify/MPVKit y las pruebas de matching, identidad, audio y persistencia. Corregir únicamente regresiones encontradas.
4. **Una IPA normal** cuando la compilación esté verde y Mosa autorice. Prueba física: reproducción real ApolloTube/Jio/addons, CD/HiFi/Hi-Res, cola/seek, pistas que se saltaban, descargas y biblioteca. El hecho de que compile no demuestra que suene.
5. **Cerrar** con la evidencia del iPhone. No reabrir los laboratorios de motor ni introducir cambios de alcance.

No se ha ejecutado una IPA con esta limpieza. No se considera cerrado el playback físico.

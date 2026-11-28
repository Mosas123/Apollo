# Apollo audit roadmap

Estado: auditoría estática sobre `main` (build 923). Cada fase se cierra con
tests de CI y una IPA; no se marca como hecha sin probarla en dispositivo.

## P0 — corrección / release

- [x] CSV picker: aceptar CSV con UTI genérico (build 923).
- [x] Progreso/“reproducido” de podcasts usando el id de catálogo (build 924).
- [x] Saneado del nombre de archivo de descargas (título y videoId con token base64url).
- [x] Alinear `IPHONEOS_DEPLOYMENT_TARGET` 26.2 con `minOSVersion`/README (metadata a 26.2).
- [x] Evitar que `SearchService` cancele búsquedas de otros consumidores.
- [x] IDs Spotify en todas las rutas de cola (quitar actual, autoplay, surprise; ahora pasan por `playCurrentSong`).
- [x] JioSaavn/addon AAC: timeout real sin esperar al perdedor; caché antes; YouTube arranca al agotar 1.5 s.

## P1 — playback y datos

- [x] Carrera RSS/YouTube: primer carrier gana sin esperar al perdedor (race no estructurada).
- [x] `startRadio` no pisa una cola si cambia la generación.
- [x] `disableShuffle` restaura por catalogID o videoId.
- [x] Evitar doble conteo en upgrade/re-selección: `startTracking` conserva epoch si el videoId ya está activo.
- [x] `SponsorBlockIntegration`: resetea `skipped` al repetir o rebobinar.
- [x] Podcast: `bestEpisode` con tolerancia 120 s y desempate por duración.
- [x] Descargas: `failedAddonKey` real, reintento y `downloadAll` con concurrencia realmente acotada.
- [x] Addons: IPs privadas bloqueadas por defecto con opt-in **Allow local network** por addon (persistido, apagado por defecto).

## P2 — catálogo y metadatos

- [x] Normalización Unicode (CJK/árabe/cirílico) sin colisiones.
- [x] Filtro explícito en Search/álbum/playlist/artista y Library local + búsqueda local.
- [x] Compartir canciones/álbumes/artistas/podcasts usa open.spotify.com cuando el ID es Spotify.
- [x] Playlist: cover completo y paginación ya no se corta cuando `totalCount` viene 0 (tope 2000).
- [x] Artwork: playlists con 2-4 covers usan mosaico en vez del cover 640; sin covers, placeholder.
- [x] Podcast: artwork de Home/filas/detalle/player usa `.podcast(show:)`; feed/artwork cacheados por show. Bio sigue viniendo de Spotify/RSS.

## P3 — seguridad, ajustes y limpieza

- [x] AI key y Podcast Index secret migrados a Keychain (borrando el valor en UserDefaults).
- [x] Descargas/CSV: nombres seguros, sin traversal y selector de CSV corregido.
- [x] `UIFileSharingEnabled`/document browser revisados; CSV usa fileImporter y no depende de document types.
- [~] Logs de URLs del player redactados (sin query/firmas); queda limpieza de ramas/código muerto.
- [x] Tests: Download, Addon manifest, RSS y migración v12 (SQLite real) cubiertos.

## Regla de cierre

1. Cambio pequeño y explicado.
2. `tree-sitter`, checks de CI y build.
3. Prueba en dispositivo del flujo afectado.
4. Si falla, se corrige antes de pasar al siguiente punto.

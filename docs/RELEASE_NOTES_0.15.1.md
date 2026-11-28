# Apollo 0.15.1

Esta versión cierra la migración al catálogo Spotify y una auditoría completa de reproducción, podcasts, artwork, importación, radio, addons y seguridad. Requiere **iOS 26.2 o posterior**. El IPA es **unsigned**: Feather, AltStore o SideStore lo re-firman con tu Apple ID.

## Catálogo y biblioteca
- Catálogo Spotify para Home, Search, Explore, artistas, álbumes, playlists y podcasts, sin cuenta.
- Biblioteca local, likes, guardados, playlists editables, descargas e historial.
- **Importación CSV** de Exportify o Soundiiz: crea una playlist local, usa Track URI de Spotify cuando existe y busca el resto en el catálogo.
- Selector de CSV corregido para archivos con UTI genérico (`text`/`data`).
- **Hide Explicit Content** aplicado a Home, búsqueda, álbum, playlist, artista y biblioteca local. Nueva columna `is_explicit` con migración v12.

## Podcasts
- Audio por **RSS del publisher** o **YouTube** como carrier; gana el primero que responde y ya no se espera al perdedor.
- Progreso y estado “reproducido” guardados por `catalogID`, no por la URL del carrier.
- Descarga de episodios RSS y previews reparadas.
- Portada oficial del show en Home, filas, detalle y player; se elimina el artwork del episodio anterior.
- SponsorBlock para podcasts que cargan por **YouTube**: salta `sponsor` y `selfpromo`. Los podcasts RSS no se tocan.
- Match de episodios con tolerancia máxima de 120 s y desempate por duración.

## Radio
- Cola aleatoria y ponderada por intención: familiar, popular, discover, deep cuts, romance, party y género de la semilla.
- Diversidad por artista/álbum y tests dorados.
- Afinidad local alimentada por el event store de reproducción; bandit con recompensas.
- `startRadio` ya no pisa una selección nueva; shuffle restaura por `catalogID`/`videoId`.
- JioSaavn/addon AAC con timeout no bloqueante (1.5 s en cold start); YouTube arranca y la calidad se mejora en background.

## Artwork y metadata
- Resolvedor compartido entre filas, cola y player: mismos covers y caché.
- Apple/Deezer hasta 1200 px; artistas por ID de Spotify; álbumes y artistas con fallback.
- Playlists con 2–4 covers usan mosaico de portadas de canciones (el cover de playlist de Spotify topa en 640).
- Géneros de MusicBrainz con fallback por release-group y género local.
- Normalización Unicode para títulos CJK/árabe/cirílico.
- Herencia del artista del álbum en todas las canciones.

## Addons y seguridad
- Compatibilidad Stremio/Eclipse, búsqueda, stream, ISRC y resolve.
- Límite de calidad en descargas; retry real entre addons; rechazo de streams cifrados.
- Manifest: solo HTTPS, sin credenciales, host sin punto final, respuesta máxima 8 MB.
- IPs privadas/CGNAT bloqueadas por defecto con opt-in **Allow local network** por addon.
- Secretos de IA y Podcast Index en **Keychain**; Qobuz ya estaba.
- URLs firmadas del player redactadas de los logs.
- Nombres de descarga saneados y `videoId` en token base64url sin traversal.

## Reproducción y estabilidad
- Cola/autoplay/Surprise Me pasan por resolución Spotify (no envían `spotify:track` a YouTube).
- Historial sin doble conteo en upgrades en caliente.
- SponsorBlock resetea segmentos al repetir/rebobinar.
- Playlists ya no se cortan si `totalCount` viene 0.
- `downloadAll` con concurrencia realmente acotada.
- CI: tests de estación, eventos, versión clean/explicit, SponsorBlock, CSV, descargas, manifest de addons, RSS y migración v12 sobre SQLite real.

## Límites conocidos
- El cover de playlist de Spotify no existe a 1200; se usa mosaico si hay 2+ covers de canciones.
- SponsorBlock en podcasts solo aplica al carrier YouTube; RSS tiene otro timeline.
- La radio en vivo depende del artwork del broadcaster.
- El motor Apolo sigue siendo opt-in/beta y se trabaja por separado.

## Instalación
Añade la fuente AltStore:

`https://raw.githubusercontent.com/Mosas123/Apollo/main/altstore.json`

O instala el IPA firmado por tu cliente desde el release.

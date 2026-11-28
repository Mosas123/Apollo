# QA manual de la auditoría

Usar build 974 o superior. Marcar cada caso; si falla, anotar pantalla y pista.

## Playback
- [ ] Pista Spotify en frío arranca sin esperar JioSaavn >2 s.
- [ ] Repetir la misma pista usa caché y arranca al instante.
- [ ] Quitar la canción actual desde la cola avanza correctamente.
- [ ] Autoplay similar y Surprise Me reproducen (no se quedan en negro).
- [ ] Cambiar de canción mientras carga una radio no pisa la selección.
- [ ] Desactivar shuffle conserva la canción actual.
- [ ] Hot upgrade de calidad no duplica el evento de historial.

## Podcasts
- [ ] Episodio RSS arranca y muestra portada oficial del show.
- [ ] Episodio YouTube arranca y también muestra portada del show, no frame.
- [ ] Progreso/“reproducido” persiste al salir y volver al show.
- [ ] Descargar un episodio RSS funciona y aparece en Downloads.
- [ ] SponsorBlock salta sponsor en un podcast que carga por YouTube (si hay segmentos).
- [ ] SponsorBlock no toca podcasts RSS.

## Catálogo / artwork
- [ ] Fila de canción y player muestran la misma portada.
- [ ] Artista: mismo avatar en ficha y filas; sin mezclar fotos.
- [ ] Álbum: portada nítida en detalle y player.
- [ ] Playlist con 2–4 covers muestra mosaico; sin covers, placeholder.
- [ ] “Hide Explicit” oculta explícitos en Home, Search, álbum, playlist, artista y Library.
- [ ] Compartir canción/álbum/artista/podcast Spotify abre open.spotify.com.

## Importación
- [ ] El selector de CSV deja elegir el archivo de Exportify.
- [ ] CSV de una playlist crea la playlist local con canciones y portadas.
- [ ] CSV con ZIP avisa que hay que descomprimirlo.

## Addons
- [ ] Nebula/Nullbeat siguen instalando y buscando.
- [ ] Un addon público reproduce y descarga.
- [ ] Addon local: sin “Allow local network” no instala; con toggle instala y funciona.
- [ ] Addon con URL no HTTPS o IP privada se rechaza.
- [ ] Descarga con calidad High no pide lossless a un addon.

## Seguridad / release
- [ ] AI key y Podcast Index secret siguen funcionando tras reiniciar (Keychain).
- [ ] No aparecen URLs firmadas completas en logs.
- [ ] Instalación en iOS 26.2 sin errores de minOS.

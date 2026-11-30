# Radio v2: roadmap

Rama: `feat/radio-v2` · base: `main` (0.15.1) · reemplaza a `feat/radio-mood-controls`.

## Principio

Cuando alguien toca **Iniciar radio** desde una canción, está pidiendo:

> "Quiero quedarme en este vibe. Dame más música que se sienta parecida, que fluya bien, y si puedes sorpréndeme con cosas buenas que no conozco… pero sin sacarme del mood ni cansarme con los mismos artistas."

La radio es **un buen DJ que entendió la canción** y sabe acompañar sin aburrir ni sacar del mood.

### Las 7 expectativas y dónde se cumplen

| # | Expectativa | Fase |
|---|---|---|
| 1 | Fidelidad al vibe (mood, energía, sensación) | 1 (anillos + vibe), 4 (energía) |
| 2 | Continuidad, nunca se detiene | 1 (pool + buffer local) |
| 3 | Descubrimiento con criterio | 1 (anillo de descubrimiento), 6 (señal YouTube) |
| 4 | No ciclar los mismos artistas | 1 (regla única de artistas) |
| 5 | Reacciona a likes y skips | 2 |
| 6 | Control sutil | 3 |
| 7 | Funciona bien durante horas | 5 |

## Lecciones de `feat/radio-mood-controls`

**Lo que rescatamos:** `DeezerRadioClient`, `ListenBrainzClient` con verificación del artista en Spotify, `RadioDiscoveryCache` en disco, `MusicBrainzClient.artistMBID` con caché de tags en disco, el patrón de generación y cancelación, y el aviso de ajuste con **Deshacer**.

**Lo que no repetimos:**
- Filtros apilados que se contradicen (arco → diversidad → secuencia → gap).
- Una caché cuya clave cambia en cada refill y nunca acierta.
- Peticiones de red en cada refill (antes eran de 12 a 20 en serie por cada 6 canciones).
- 500 líneas y 28 variables de radio dentro de `NowPlaying`.
- Dos sistemas de mood distintos.
- Textos mezclados en español e inglés.
- Likes contados como skips.

## Arquitectura

```
NowPlaying ──(5 eventos)──▶ RadioSession (@MainActor, @Observable)
                               │  estado: seed, ajustes, historial, feedback
                               ├─▶ RadioPicker        (puro, sin red, con tests)
                               ├─▶ RadioFeedbackPolicy (puro, con tests)
                               └─▶ RadioPoolBuilder   (actor, toda la red)
                                      Spotify · Deezer · ListenBrainz · [YouTube como señal]
```

- **`RadioSession`**: dueña de toda la sesión. `NowPlaying` solo avisa: `start`, `trackStarted`, `skipped`, `liked` y `queueNeedsMore`.
- **`RadioPoolBuilder`**: arma el pool **una vez** al iniciar (unas 150 canciones, fuentes en paralelo). Solo vuelve a la red para rellenarlo en segundo plano.
- **`RadioPicker`**: elige las siguientes canciones desde el pool **sin red** y en el acto. Es donde viven las reglas.

---

## Fase 0: base y CI

- [x] Rama `feat/radio-v2` desde `main`.
- [x] PR en borrador (#84): el workflow *Nightly Build* compila y sube la IPA en cada push.
- [x] `scripts/test-radio-v2.sh` con las políticas puras, conectado a *Nightly Build* y a *Station Policy Checks*.

**Aceptación:** el PR genera la IPA en verde.

## Limpieza del motor anterior

- [x] Eliminado el motor viejo: `StationService`, `StationIntentMix`, `StationDiversityPolicy`, `RadioLearningStore`, `RadioBanditStore`, `RadioTasteStore`, `CatalogEmbeddingStore`, `RadioMetrics`, el diagnóstico viejo, la hoja "Customize Radio" (`RadioOptions`/`RadioStyle`) y la radio de YouTube (`fetchRadio`, RDAMVM).
- [x] "Similar a esta canción", Sorpréndeme y Daily Discover usan `RadioSuggestions` (motor v2).
- [x] "Autoplay similar" al final de una cola normal inicia una radio v2 desde la última canción.
- [x] La radio en vivo (emisoras) no se toca: es otra función.

## Fase 1: núcleo (sesión, pool y cola infinita)

**Estado:** implementada; IPA compilada en el PR #84. Falta QA en el iPhone.

**Pool en anillos**, cada candidata con `ring`, `vibe` (0–1), `artistKey` y `source`:

| Anillo | Qué es | Fuentes |
|---|---|---|
| 0 · Ancla | Artista del seed, su álbum y sus éxitos | Spotify artist overview + álbum |
| 1 · Cercano | Artistas relacionados, mismo género | Spotify related + Deezer `/artist/radio` |
| 2 · Descubrimiento | Vecinos de los vecinos, co-escucha | ListenBrainz (verificado) + Deezer related |

**Vibe:** base del anillo, más un bono por **consenso** (si la canción o el artista aparece en varias fuentes), más los tags de MusicBrainz compartidos con el seed.

**Mezcla según Descubrimiento** (anillo 0 / 1 / 2):
- Familiar: 50 / 40 / 10
- Equilibrado: 25 / 50 / 25
- Explorar: 10 / 40 / 50

**Regla única de artistas.** No hay otro filtro.
- Distancia mínima entre canciones del mismo artista: Enfocada 3, Equilibrada 5, Variada 8.
- Máximo por cada 20 canciones: 4 / 3 / 2.
- Ninguna canción se repite en la sesión.

**Cola infinita:**
- Siempre hay **5 o más** canciones por delante, elegidas del pool en el acto.
- Cuando quedan menos de 40 candidatas sin usar, se rellena el pool en segundo plano, expandiendo desde las canciones que funcionaron.
- Si no queda nada, se reconstruye desde la canción actual. Si eso falla, se usa `StationService` como último recurso. **Nunca silencio.**

**Aceptación (tests puros):**
- En 300 selecciones, ninguna violación de la distancia ni del tope.
- La mezcla por anillo se cumple con un margen de ±10 %.
- Cero repeticiones.
- El picker no hace ninguna llamada de red.

## Fase 2: feedback simple y predecible

**Estado:** implementada (`RadioFeedbackPolicy`, foco del picker, aviso con Deshacer en la Queue). Falta QA en el iPhone.

| Evento | Efecto |
|---|---|
| Like | Artista ×1.3 en la sesión; la canción pasa a ser semilla secundaria del pool |
| Skip antes de 30 s | Artista ×0.6 |
| 2 skips tempranos del mismo artista | Artista fuera de la sesión |
| Skip después de 30 s | Señal débil, artista ×0.85 |
| 3 skips tempranos seguidos | Re-centrar en la última canción con like o escuchada completa; aviso con **Deshacer** |

- Solo se reconstruye lo que viene: la canción actual, la siguiente (que puede estar precargada) y las canciones que agregaste tú no se tocan.
- El re-centrado prefiere durante 8 canciones al artista de la canción ancla y a sus relacionados, sin romper la regla de variedad.

**Aceptación:** tests puros de `RadioFeedbackPolicy` para cada fila de la tabla.

## Fase 3: controles en la Queue (fila compacta)

- Encabezado: **Radio · basada en «canción»**.
- Fila compacta siempre visible con 3 menús:
  - **Descubrimiento**: Familiar / Equilibrado / Explorar
  - **Variedad**: Enfocada / Equilibrada / Variada
  - **Energía**: Más calmada / Igual / Más energía (activa desde la fase 4)
- Cada cambio vuelve a elegir **solo** las próximas canciones, sin red y con un debounce de 600 ms.
- Todos los textos van en `Localizable.strings` (en, es, fr, pt-BR, zh).

**Aceptación:** cambiar un control actualiza la cola en menos de 100 ms y no hace peticiones de red.

## Fase 4: energía por capas, abierta a providers y add-ons

No hay datos de energía gratis y completos desde que Spotify cerró `audio-features` (nov. 2024). La energía **no depende de un solo servicio**: es una cadena de fuentes (`RadioEnergySource`) que se consulta en orden, y cada fuente nueva (un provider, un add-on) se enchufa sin tocar la radio.

| Orden | Fuente | Qué da | Datos que gasta |
|---|---|---|---|
| 1 | Caché en disco (por canción, 30 días) | Lo que ya se midió antes | Nada |
| 2 | **El audio que ya suena** (ApoloEngine): las dos rutas (AVPlayer con `MTAudioProcessingTap` y libavcodec con PCM Float32) exponen los buffers a un observador. iOS 27: Music Understanding en modo stream. iOS 26: analizador propio (volumen con `LoudnessAnalyzer` + densidad de ataques) | Energía real de cada canción que suena, y por artista para estimar las que vienen | Nada |
| 3 | **Prefetch de la siguiente** (ApoloEngine): cuando Apollo pre-resuelve la siguiente canción, el motor baja su primera ventana de 1 MB, la analiza y la reutiliza al reproducir | Energía de la siguiente antes de que suene | Nada extra (son los mismos bytes), y además arranca más rápido |
| 4 | **Add-ons del usuario** con la capacidad `metadata` | `bpm`, `energy` (0–1), `loudness`: campos opcionales en la respuesta de metadata | Lo que decida el add-on |
| 5 | **Archivos descargados** + Music Understanding (iOS 27+, en el dispositivo) | BPM (Rhythm), energía y empuje (Pace), volumen (Loudness) | Nada, el audio ya está en el iPhone |
| 6 | Deezer `/track/isrc:{isrc}` (coincidencia exacta por ISRC) | `bpm` + `gain` | Un JSON pequeño por canción |
| 7 | Volumen de los formatos que ya se reprodujeron (`FormatEntity.loudnessDb`) | Volumen | Nada |
| 8 | Tags de MusicBrainz | Energía aproximada | Ya en caché |
| Opcional | Preview de 30 s de Deezer + Music Understanding | Análisis completo | ~0,5 MB por canción; apagado por defecto, con un ajuste "Mejor precisión de energía (usa más datos)" |

- Solo se mide el seed y las **próximas ~10** canciones.
- Las fuentes 2 y 3 requieren un PR en **ApoloEngine** (API pública de observador de PCM y precarga de la primera ventana). Con mpv, la ruta por defecto, se puede leer el volumen con filtros lavfi (`astats`/`ebur128`) mediante `af-metadata` (por verificar); el ritmo, no.
- La energía medida al sonar mejora la estimación de las siguientes canciones del mismo artista, y la regla de fluidez compara con la energía **real** de la canción actual.
- El BPM puede venir a la mitad o al doble: se normaliza contra el seed.
- Energía "Igual" = la del seed ±0.15; "Más calmada" la baja 0.25; "Más energía" la sube 0.25.
- **Fluidez:** salto máximo de 0.25 en energía entre dos canciones seguidas.
- La capacidad `metadata` de los add-ons ya está reservada en el manifiesto pero no tiene endpoint: esta fase define su respuesta (campos opcionales) y documenta cómo un add-on puede aportar características de audio.
- Descartadas por ahora: ReccoBeats (poco confiable según los foros), GetSongBPM (solo da BPM y exige un enlace de vuelta), y las de pago (FreqBlog, Soundcharts, Cyanite). Un add-on del usuario puede envolver cualquiera de ellas si quiere.

**Aceptación:** QA en iPhone con iOS 27 y con iOS 26; cobertura de energía y fuente usada visibles en el diagnóstico.

**Por investigar:** la API privada de Qobuz tendría recomendaciones a partir de canciones semilla. Podría ser una fuente de descubrimiento para quien tenga Qobuz configurado (Fase 5/6).

## Fase 5: sesiones largas (horas)

- **Correa:** cada ~25 canciones se elige una ancla nueva entre las que funcionaron. Se descarta cualquier candidata con un vibe frente al seed original menor que 0.35.
- Ninguna canción se repite. Después de 2 h, cada artista tiene un cooldown de 30 min.
- El pool se refresca alrededor de la ancla nueva.

**Aceptación:** simulación pura de 6 h, sin repeticiones, sin loops de artistas y sin que el vibe se salga de la correa.

## Fase 6: YouTube Music como señal (opcional, por decidir)

- Se lee la radio `RDAMVM` **solo para sacar nombres** (título y artista).
- Cada nombre se busca en Spotify con coincidencia exacta. **Nunca se reproduce nada de YouTube**, así que no se cuelan videos.
- Si un nombre no aparece en Spotify, se descarta.
- Solo aporta al bono de consenso del vibe.
- Desactivado por defecto hasta pasar QA.

## Fase 7: diagnóstico, QA y merge

- Diagnóstico en Ajustes → Radio: tamaño del pool por anillo, mezcla real, distancia mínima observada, likes y skips, cobertura de energía, rellenos.
- Checklist de QA en dispositivo: inicio, 1 h, 3 h, cambios de controles, likes y skips, modo avión.
- Merge a `main` solo con QA y un build estable.

## Regla de cierre de cada fase

Cambio pequeño → tests puros → push → IPA de CI → QA en iPhone → marcar la fase.

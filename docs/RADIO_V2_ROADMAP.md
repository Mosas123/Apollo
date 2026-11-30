# Radio v2: roadmap

Rama: `feat/radio-v2` · base: `main` (0.15.1) · reemplaza a `feat/radio-mood-controls`.

## Principio

Cuando alguien toca **Iniciar radio** desde una canción, está pidiendo:

> "Quiero quedarme en este vibe. Dame más música que se sienta parecida, que fluya bien, y si puedes sorpréndeme con cosas buenas que no conozco… pero sin sacarme del mood ni cansarme con los mismos artistas."

La radio es **un buen DJ que entendió la canción** y sabe acompañar sin aburrir ni sacar del mood.

### Las 7 expectativas y dónde se cumplen

| # | Expectativa | Fase |
|---|---|---|
| 1 | Fidelidad al vibe (mood, energía, sensación) | 1 (anillos + vibe), 4 (energía y género por canción), 6 (co-escucha) |
| 2 | Continuidad, nunca se detiene | 1 (pool + buffer local) |
| 3 | Descubrimiento con criterio | 1 (anillo de descubrimiento), 6 (co-escucha) |
| 4 | No ciclar los mismos artistas | 1 (regla única de artistas) |
| 5 | Reacciona a likes y skips | 2 |
| 6 | Control sutil | 3 |
| 7 | Funciona bien durante horas | 5 (correa, descanso de artistas, escucha pasiva) |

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
- Cuenta **todos los artistas acreditados**: si el artista semilla sale como invitado (feat., «A, B», «A & B», «A x B» o «(feat. B)» en el título), esa canción cuenta como suya para la distancia y el tope. Lo mismo vale para sacar a un artista de la sesión y para el descanso de las sesiones largas.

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

**Estado:** implementada (encabezado, fila de controles, lead-in seguro). Falta QA en el iPhone.

- Encabezado: **Radio · basada en «canción»**.
- Fila compacta siempre visible con 3 menús:
  - **Descubrimiento**: Familiar / Mezcla / Explorar
  - **Variedad**: Enfocada / Equilibrada / Variada
  - **Energía**: Más calmada / Igual / Más energía (activa desde la fase 4)
- Cada cambio vuelve a elegir **solo** las próximas canciones de la radio, al instante y sin red (la actual, la siguiente y las que agregaste tú no se tocan).
- Todos los textos van en `Localizable.strings` (en, es, fr, pt-BR, zh).
- **Lead-in seguro** (del análisis de psicología del streaming): las primeras 5 canciones de cada radio salen solo de los anillos ancla y cercano, ordenadas por vibe. El descubrimiento entra después: ahí se decide el "esta app me entiende".
- Los controles son de la sesión: cada radio nueva empieza en Mezcla / Equilibrada.

**Aceptación:** cambiar un control actualiza la cola en menos de 100 ms y no hace peticiones de red.

## Fase 4: energía por capas, abierta a providers y add-ons

**Estado:** implementada la cadena base (`RadioEnergyProvider`): caché → descargas + Music Understanding (iOS 27) → Deezer por ISRC o título/artista → tags del seed. Energía por artista como estimación, objetivo según el control de Energía, penalización fuera de tolerancia y regla de fluidez suave. Pendiente: add-ons con `metadata` (falta definir el protocolo con un add-on real para probar), el análisis opcional de previews y el volumen de `FormatEntity`. Falta QA en el iPhone.

No hay datos de energía gratis y completos desde que Spotify cerró `audio-features` (nov. 2024). La energía **no depende de un solo servicio**: es una cadena de fuentes (`RadioEnergySource`) que se consulta en orden, y cada fuente nueva (un provider, un add-on) se enchufa sin tocar la radio.

**Regla:** esta fase **no toca los motores de reproducción**. ApoloEngine está en desarrollo y será el motor único; mpv se va a retirar. Todo lo de abajo funciona sin depender de ninguno de los dos.

### Cadena actual (sin motores)

| Orden | Fuente | Qué da | Datos que gasta |
|---|---|---|---|
| 1 | Caché en disco (por canción, 30 días) | Lo que ya se midió antes | Nada |
| 2 | **Add-ons del usuario** con la capacidad `metadata` | `bpm`, `energy` (0–1), `loudness`: campos opcionales en la respuesta de metadata | Lo que decida el add-on |
| 3 | **Archivos descargados** + Music Understanding (iOS 27+, en el dispositivo) | BPM (Rhythm), energía y empuje (Pace), volumen (Loudness) | Nada, el audio ya está en el iPhone |
| 4 | Deezer `/track/isrc:{isrc}` (coincidencia exacta por ISRC) | `bpm` + `gain` | Un JSON pequeño por canción |
| 5 | Volumen ya guardado de los formatos reproducidos (`FormatEntity.loudnessDb`) | Volumen | Nada |
| 6 | Tags de MusicBrainz | Energía aproximada | Ya en caché |
| Opcional | Preview de 30 s de Deezer + Music Understanding (iOS 27) | Análisis completo | ~0,5 MB por canción; apagado por defecto, con un ajuste "Mejor precisión de energía (usa más datos)" |

- Solo se mide el seed y las **próximas ~10** canciones.
- El BPM puede venir a la mitad o al doble: se normaliza contra el seed.
- La energía medida de una canción mejora la estimación de las siguientes del mismo artista.
- Energía "Igual" = la del seed ±0.15; "Más calmada" la baja 0.25; "Más energía" la sube 0.25.
- **Fluidez:** salto máximo de 0.25 en energía entre dos canciones seguidas.
- **Semilla sin datos:** si ninguna fuente conoce la energía de la semilla, la reemplaza la mediana de sus vecinos ya medidos (anillos ancla y cercano, mínimo 3). Mientras tanto el control de Energía se puede tocar y explica su estado («Midiendo la energía…» o «Aún no hay datos de energía para esta radio»). Deezer acepta cualquiera de los artistas acreditados y prueba una búsqueda más simple si la estricta no encuentra nada.
- La capacidad `metadata` de los add-ons ya está reservada en el manifiesto pero no tiene endpoint: esta fase define su respuesta (campos opcionales) y documenta cómo un add-on puede aportar características de audio.
- Descartadas por ahora: ReccoBeats (poco confiable según los foros), GetSongBPM (solo da BPM y exige un enlace de vuelta), y las de pago (FreqBlog, Soundcharts, Cyanite). Un add-on del usuario puede envolver cualquiera de ellas si quiere.

### Artistas y álbumes que mezclan géneros

Un álbum puede juntar salsa con reggaeton (y un artista también). "Mismo álbum" o "mismo artista" no significa "mismo sonido":

- [x] Las canciones del álbum del seed entran como **cercanas, a un salto**, con el motivo "Del álbum…", y ya no como ancla.
- [x] El **lead-in** prefiere canciones cuya **energía propia** coincide con la del seed.
- [x] La energía promedio de un artista solo se usa para estimar sus otras canciones si sus mediciones **coinciden** (diferencia ≤ 0.2); si el artista es variado, cada canción necesita su propia medición.
- [x] Se miden primero las canciones del artista y del álbum del seed, y con esas mediciones la apertura de la cola **se refina una sola vez**.
- [x] **Género por canción:** el mismo dato que ya usa el enriquecimiento del catálogo (`primaryGenreName` de Apple por track, vía la búsqueda de iTunes, en caché 30 días). Mismo género que el seed suma, distinto resta, desconocido es neutro. Una canción solo "confirma" en el lead-in si ninguna señal conocida (energía o género) la contradice. Presupuesto de 3 consultas a Apple por ronda porque ese servicio tiene límite.
- Nota: para comparar se usa **solo** la fuente de Apple; el género de la base de datos puede venir de MusicBrainz por artista y daría falsos "no coincide".
- [ ] Si Apple le pone a todo un álbum el mismo género, la energía es la única que separa. Señales extra posibles más adelante: YouTube Music como señal de nombres (Fase 6) y la actividad de instrumentos de Music Understanding (descargas hoy, audio en vivo con ApoloEngine).

### Cuando ApoloEngine sea el motor único (más adelante)

Se suman dos fuentes al inicio de la cadena, sin gastar datos extra:
- **El audio que ya suena:** las dos rutas de ApoloEngine (AVPlayer con `MTAudioProcessingTap` y libavcodec con PCM Float32) exponen los buffers a un observador. iOS 27: Music Understanding en modo stream. iOS 26: analizador propio (volumen con `LoudnessAnalyzer` + densidad de ataques).
- **Prefetch de la siguiente:** cuando Apollo pre-resuelve la siguiente canción, el motor baja su primera ventana de 1 MB, la analiza y la reutiliza al reproducir.

Esto requiere un PR en ApoloEngine y se hace **solo cuando Nelson lo indique**.

**Aceptación:** QA en iPhone con iOS 27 y con iOS 26; cobertura de energía y fuente usada visibles en el diagnóstico.

**Por investigar:** la API privada de Qobuz tendría recomendaciones a partir de canciones semilla. Podría ser una fuente de descubrimiento para quien tenga Qobuz configurado (Fase 5/6).

## Fase 5: sesiones largas (horas)

**Estado:** implementada (`RadioLongSessionPolicy` + sesión). Falta QA en el iPhone.

- **Correa:** cada 25 canciones la radio se re-ancla en la canción más reciente que funcionó (like o escuchada completa), siempre que esté a 3 saltos o menos del seed; si no, en el seed. Cada salto desde el seed baja el vibe de lo que trae, y nada por debajo de 0.35 entra a la cola.
- **Descanso de artistas:** después de 2 horas, un artista descansa 30 minutos entre reproducciones (además de la regla de variedad).
- **Escucha pasiva** (del análisis de psicología): si nadie toca la radio en 20 minutos (sin skips, likes ni controles), el descubrimiento se limita a Mezcla. Así nada suena demasiado raro mientras nadie está mirando. Al volver a tocar algo, todo vuelve a como lo dejaste.
- Ninguna canción se repite en la sesión.
- Todas estas reglas son **suaves**: si alguna dejara la cola sin canciones, se ignora antes que quedarse en silencio.

**Aceptación:** simulación pura de 6 horas (unas 100 canciones) sin repeticiones, con la regla de artistas y el descanso respetados. ✅ en tests.

## Fase 6: YouTube Music como señal de co-escucha (solo nombres)

**Estado:** implementada (`RadioYouTubeSignal`). Ajuste "Co-escucha de YouTube Music" en Ajustes → Reproductor → Radio, **encendido** para poder compararlo en QA. Falta QA en el iPhone.

- Al iniciar la radio se lee la radio `RDAMVM` de la canción en YouTube Music, una sola petición con caché de 7 días.
- Solo se toman **título y artista**, y solo de pistas de audio oficiales o videos oficiales; covers, lyric videos y subidas de usuarios se descartan.
- Cada nombre se busca en Spotify con **coincidencia exacta**. Lo que no aparece se descarta. **Nada se reproduce desde YouTube.**
- Las canciones que ya estaban en el pool solo se **marcan** como "se escuchan juntas"; las nuevas entran como cercanas con ese motivo.
- "Se escuchan juntas" da un bono pequeño y cuenta como señal que **confirma** en el lead-in, pero **nunca pasa por encima** de una energía o un género conocidos que contradigan al seed.
- Con un seed de Spotify, se espera hasta 12 s a que su versión reproducible de YouTube esté resuelta. Si no la hay (por ejemplo, suena por un add-on), la radio sigue sin esta señal.
- Si YouTube cambia o falla, la radio sigue con el resto de fuentes.

## Fase 8: coherencia de idioma

**Estado:** implementada (PR #84). Falta QA en el iPhone.

- El idioma de cada canción sale de su letra en LRCLIB (el proveedor que ya usa la pantalla de letras), reconocido en el iPhone con NaturalLanguage. El título solo se usa si es largo y claro. Caché de 90 días.
- El objetivo es el idioma de la semilla (o el que comparten las semillas). Mismo idioma suma un poco; distinto resta.
- El idioma **solo objeta**: una canción en otro idioma no puede abrir la radio, pero compartir idioma no confirma nada por sí solo.

## Fase 9: memoria entre sesiones

**Estado:** implementada (PR #84). Falta QA en el iPhone.

- Likes, skips y canciones completas se recuerdan **por artista** entre sesiones y se desvanecen (vida media de un mes). En una radio nueva son un empujón suave (×0.55 a ×1.6), nunca un bloqueo.
- Las canciones que una radio ya puso esta semana bajan: ×0.9 después de una vez, ×0.8 después de dos y ×0.7 desde tres.
- **Apertura rotativa:** se recuerdan las canciones con las que abrió cada radio (por canción semilla). Si inicias otra vez la radio de la misma canción, esas canciones se quedan atrás (×0.7 los primeros 3 días, ×0.85 hasta una semana) y la apertura sale de otras igual de seguras. Pueden sonar más adelante en la sesión. El diagnóstico muestra cuántas se quedaron atrás.
- Todo vive en el dispositivo (Application Support). Botón "Borrar la memoria de la radio" en Ajustes → Reproductor → Radio.

## Fase 10: radio desde varias canciones

**Estado:** implementada (PR #84). Falta QA en el iPhone.

- "Iniciar radio" en el menú de una playlist: hasta 5 semillas repartidas por la lista y por artistas distintos. Empieza a sonar la primera.
- Los pools de todas las semillas se juntan; los artistas en los que coinciden varias semillas suben. Las demás semillas nunca se eligen como canciones y sirven de anclas.
- Los objetivos son lo que comparten las semillas: energía promedio, y el género y el idioma más comunes.
- El encabezado dice "Basada en «nombre de la playlist»".

## Fase 7: diagnóstico, QA y merge

**Estado:** ✅ terminada. Diagnóstico implementado (`RadioDiagnostics` + `RadioDiagnosticsView`, oculto tras el modo desarrollador desde Apollo Brain B0), QA en el iPhone y **merge a `main` el 30 de nov. de 2026 (squash d57b904, PR #84)**.

- [x] Diagnóstico en Ajustes → Reproductor → Radio → **Diagnóstico de la radio**, en vivo mientras está abierto (se actualiza cada 2 s, solo números locales):
  - Sesión: semilla, estado (activa, escucha pasiva o terminada hace X min) y controles.
  - Pool: candidatas por anillo, sin usar, rellenos en segundo plano y qué hizo YouTube.
  - Cola: elegidas por anillo, mezcla real frente a la objetivo, la **menor distancia observada** entre canciones que comparten artista (contando invitados) frente a la regla, y cuántas traen invitados.
  - Feedback: likes, skips tempranos y tardíos, completas, re-centrados, re-anclajes y artistas sacados.
  - Energía: estado, referencia y **de dónde salió** (deezer, tags, análisis o vecinos), objetivo, canciones medidas y cobertura de las próximas.
  - Género, idioma y artistas recordados de radios anteriores.
  - Los últimos 40 eventos con el minuto en que pasaron.
- [x] Botón **Copiar reporte**: texto plano en inglés para pegarlo en un reporte de error.
- [x] Al terminar una radio, la pantalla muestra la última sesión.
- Checklist de QA en dispositivo: inicio, 1 h, 3 h, cambios de controles, likes y skips, modo avión.
- Merge a `main` solo con QA y un build estable.

## Regla de cierre de cada fase

Cambio pequeño → tests puros → push → IPA de CI → QA en iPhone → marcar la fase.

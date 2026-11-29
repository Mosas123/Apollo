# Radio: roadmap definitivo

Rama: `feat/radio-mood-controls` · base: main 0.15.1 · última build: 990.

## Principio

La radio es una **extensión de la canción seed**, no un recomendador genérico. Debe mantener el vibe, descubrir con criterio, responder a likes/skips y acompañar durante horas sin repetirse ni fatigarse.

Frase guía: **“Más de esta canción, con sorpresas buenas, y que yo pueda afinar.”**

## Estado actual (Fase 0, build 990)

- [x] `RadioTuning`: descubrimiento, variedad de artistas, energía y modo Pure.
- [x] Controles en Queue: Familiar/Balanced/Explore, Focused/Balanced/Varied, Calm/Balanced/Energetic, Personal/Pure.
- [x] Lead-in de hasta 8 con prioridad por intención y mood del seed.
- [x] Mood del seed por tags MusicBrainz; filtro party/romance opuesto salvo override de energía.
- [x] Retune del futuro de la cola, conservando actual e historial.
- [x] Feedback inicial: 2 skips, mismo artista suprimido, likes refuerzan; cooldown.
- [x] Cache key incluye tuning, Pure y artistas suprimidos/boosteados.
- [x] Tests: RadioMood, RadioLeadInPolicy, RadioFeedback, StationIntentMix.
- [ ] Energía/BPM real: Spotify audio-features no disponible; Deezer por pista es demasiado costoso.

---

## Fase 1 — Motor de sesión + refill infinito

**Objetivo:** la radio nunca se queda sin cola y conserva la misma sesión.

- [~] Estado de sesión en NowPlaying: seed/options/tuning/feedback/inicio/última interacción/historial de claves; falta historial de artistas con timestamp (Fase 2/4).
- [x] `ensureRadioBuffer`: se dispara al quedar ≤3, añade por detrás sin tocar actual/historial.
- [x] Mantiene 3–5 por delante (refill normal 10, largo 18, activo 6).
- [x] Lotes 8–12 / 15–25 / 4–6; `RadioRefillPolicy` + tests.
- [x] Deduplicación por cola/historial + ventana de artistas en RadioSequencePolicy.
- [x] Una generación; cancela refill al retunear/terminar sesión.
- [~] Fallback con canción actual; falta reintento explícito si también queda vacío.
- [~] Refill invisible; falta QA de continuación al final.

**Aceptación:** simular llegar a la última canción; siempre hay 3–5 por delante, sin duplicados y sin pausa.

## Fase 2 — Arco de 12 + ventanas de artistas + fluidez

**Objetivo:** la cola tiene forma y no cansa al principio.

- [x] Arco de las primeras 12:
  - 1–2 ancla; 3–6 similares+vecinos; 7–9 descubrimiento controlado; 10–12 variedad/exploración.
- [x] Máximo 2 seguidas (RadioSequencePolicy).
- [x] Ventana de 10 con 2–3 según variedad.
- [x] Separación mínima por artista 6/10/12 según duración de sesión.
- [~] Se usa el orden de la cola para el gap; falta historial de artistas con timestamp de 2–3 h.
- [x] Filtro básico de continuidad de mood en RadioSequencePolicy.
- [x] Retune afecta las siguientes canciones; QA de 4–6 pendiente.

**Aceptación:** golden test del arco 1–12, sin 3 seguidas del mismo artista y con caps de ventana correctos.

## Fase 3 — Feedback graduado y memoria corta

**Objetivo:** likes/skips importan, sin volver la radio inestable.

- [x] Memoria de últimos 8 eventos con decaimiento de recencia.
- [x] Skips <20 s fuerte, <80% media, casi al final débil.
- [x] 1 skip suave; 2 mismo artista/estilo claro; 3 seguidos cambio de rumbo.
- [x] 1 like empujón sin retune; 2 seguidos inclinan; 3+ modo refuerzo.
- [x] Like + skip mismo artista castiga el estilo saltado, no el artista.
- [x] 3 skips seguidos suben exploración/variedad y bajan energía leve.
- [~] `styleKey` por género/álbum; embeddings reales pendientes.
- [x] Decisiones graduadas; un retune con cooldown, single like no retunea.
- [x] Tests de RadioFeedback v3 (likes, skips, agresivo, like+skip).

**Aceptación:** 3 likes seguidos entran en refuerzo; 3 skips seguidos cambian rumbo; el caso like+skip no castiga al artista entero.

## Fase 4 — Sesiones largas: olas, fatiga y modos

**Objetivo:** 4–6 h sin monotonía ni fatiga.

- [x] Olas de 60 min: anclaje → expansión → regreso (RadioWavePolicy).
- [~] La fase de expansión/regreso aporta la micro-variación; falta subestilo/deep cut explícito.
- [x] Gap mínimo por artista 6/10/12 canciones según <1h/1-3h/3h+.
- [x] Fatiga: ≥2h, ≥8 tracks y ≥50% skips recientes → más variedad, menos energía; cooldown 10 min.
- [x] Cooldown/histéresis de fatiga.
- [x] Presets Balanced/Sleep/Store/Work/Party en Queue.
- [~] Memoria de sesión de 3h para tracks/skips; falta persistencia entre sesiones.
- [ ] Guardado entre sesiones opcional (no implementado).

**Aceptación:** simulación de 4 h con skips/likes; no loop de artistas, no degradación del mood, fatiga detectada.

## Fase 5 — Descubrimiento real y diversidad

- [x] ListenBrainz similar-artists/json cacheado en disco por MBID; prefetch en background, uso en siguiente refill.
- [x] Ventana de 10 + gap por artista; falta canción/álbum por ventana.
- [~] Co-ocurrencia solo si discovery ≥0.35; mixer y arco ponderan; falta métrica/ratio explícito.
- [x] Deezer Radio primario + related fallback; artista Deezer cacheado en disco.
- [~] Tests de políticas; falta test con SongItem/DB de repetición.

## Fase 6 — UX, diagnóstico y QA

- [x] stationReason ya muestra más de/género/similar; descubrimiento/co-ocurrencia añadido.
- [x] Modos Sleep/Store/Work/Party + presets Quedarme aquí/Explorar/Sorpréndeme.
- [x] Aviso de ajuste con Deshacer.
- [x] Diagnóstico live en Ajustes → Radio: seed, tiempo, ola, modo, cola, refills, likes/skips, artistas, discovery, fatiga, tuning.
- [~] Tests puros de arco/refill/mood/feedback/wave/fatigue/presets; falta simulación completa.
- [x] Métricas live de sesión en el diagnóstico.
- [ ] QA dispositivo.
- [~] Refill/retune con generación y cancelación; falta QA de rendimiento.
- [ ] Merge a main solo con QA y build estable.

## Dependencias

1. Fase 1 (sesión + refill) es requisito de 2 y 4.
2. Fase 2 (arco + ventanas) es requisito de 5.
3. Fase 3 (feedback) necesita `styleKey`; puede ir en paralelo a 2.
4. Fase 4 depende de 1 y 2.
5. Fase 6 cierra cada fase, no solo al final.

## Regla de cierre

Cambio pequeño → tests de política/engine → build de rama + IPA → QA manual → marcar fase.

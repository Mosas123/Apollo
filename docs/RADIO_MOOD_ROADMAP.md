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
- [~] Deduplicación por cola/historial y exclusión en StationService; falta ventana de artistas (Fase 2).
- [x] Una generación; cancela refill al retunear/terminar sesión.
- [~] Fallback con la canción actual; falta retry explícito si también queda vacío.
- [~] Refill invisible; falta QA de continuación al final.

**Aceptación:** simular llegar a la última canción; siempre hay 3–5 por delante, sin duplicados y sin pausa.

## Fase 2 — Arco de 12 + ventanas de artistas + fluidez

**Objetivo:** la cola tiene forma y no cansa al principio.

- [ ] Arco de las primeras 12:
  - 1–2: ancla muy cerca del seed (mismo artista o vibe casi idéntico).
  - 3–6: similares + artistas vecinos.
  - 7–9: similares + descubrimiento controlado.
  - 10–12: más variedad de artistas + exploración ligera.
- [ ] Máximo **2 canciones seguidas** del mismo artista.
- [ ] Ventana de 10: máximo **2–3** del mismo artista (variedad del usuario endurece).
- [ ] Largo plazo: separación mínima por artista de **6–8** canciones en 0–1 h, **10–12** en 1–3 h, **12–15** en 3+ h.
- [ ] Registrar artistas de las últimas 2–3 h.
- [ ] `RadioFlowPolicy`: rechazar saltos bruscos de mood/energía entre canciones.
- [ ] Los controles deben notarse en **4–6** canciones.

**Aceptación:** golden test del arco 1–12, sin 3 seguidas del mismo artista y con caps de ventana correctos.

## Fase 3 — Feedback graduado y memoria corta

**Objetivo:** likes/skips importan, sin volver la radio inestable.

- [ ] Memoria de últimos **6–8** eventos, con más peso a lo reciente.
- [ ] Skips por tiempo: **<20 s fuerte**, **30–60 s media**, casi al final débil.
- [ ] 1 skip: suave; 2 del mismo artista/estilo: claro; 3 misma dirección: cambio notable.
- [ ] 1 like: empujón suave; 2–3 seguidos: inclinación clara; **3+ = modo refuerzo** (baja exploración).
- [ ] Like + skip del mismo artista: priorizar el **estilo de la canción liked**, no al artista completo.
- [ ] 3 skips seguidos: ajuste agresivo (subir exploración o cambiar foco de energía/mood).
- [ ] `styleKey` por canción (tags/álbum; embeddings después) para castigar estilos, no solo artistas.
- [ ] Un solo retune agregado por decisión; no uno por interacción.
- [ ] Tests de secuencias like/skip → deltas y supresiones esperadas.

**Aceptación:** 3 likes seguidos entran en refuerzo; 3 skips seguidos cambian rumbo; el caso like+skip no castiga al artista entero.

## Fase 4 — Sesiones largas: olas, fatiga y modos

**Objetivo:** 4–6 h sin monotonía ni fatiga.

- [ ] Olas de **45–75 min**: anclaje → expansión → regreso.
- [ ] Micro-variaciones cada **40–60 min**: energía leve, subestilo cercano o deep cut; luego regresar.
- [ ] Ventanas de artista por antigüedad (Fase 2) aplicadas al refill.
- [ ] Detección de fatiga: tasa de skips de 20–30 min contra línea base; si sube, más variedad, menos intensidad y novedad más suave.
- [ ] Histéresis para no oscilar.
- [ ] Modos/presets: Dormir/Relax (estable y suave), Tienda (variedad alta sin romper mood), Trabajo (flujo estable), Fiesta (energía/dinamismo).
- [ ] Memoria larga de sesión: artistas sobrerrepresentados, caminos rechazados y direcciones con like.
- [ ] Guardado entre sesiones opcional y con consentimiento.

**Aceptación:** simulación de 4 h con skips/likes; no loop de artistas, no degradación del mood, fatiga detectada.

## Fase 5 — Descubrimiento real y diversidad

- [ ] Co-escucha/co-ocurrencia (ListenBrainz) como fuente de descubrimiento.
- [ ] Límite de repetición por canción/álbum/artista por sesión y por ventana.
- [ ] Ratio de descubrimiento ligado al control Familiar↔Descubrir.
- [ ] Fuentes editoriales/addons como candidatos secundarios, nunca por encima del vibe.
- [ ] Tests de repetición, ratio de artistas nuevos y diversidad.

## Fase 6 — UX, diagnóstico y QA

- [ ] Razón visible por canción: “Más de X”, “Mismo género”, “Descubrimiento”, “Deep cut”.
- [ ] Presets visibles: “Quedarme aquí”, “Explorar un poco”, “Sorpréndeme”.
- [ ] Aviso de ajuste con **Deshacer**.
- [ ] Diagnóstico: seed, tuning, ola, fatiga, fuentes y motivo de cada elección.
- [ ] Golden tests de cola completa con RNG sembrado y simulaciones de sesión.
- [ ] Métricas: skip rate, repetición, artistas nuevos, tiempo hasta primer skip.
- [ ] QA dispositivo: salsa, reguetón, balada, rock, dormir/tienda/trabajo/fiesta.
- [ ] Rendimiento: retune/refill sin bloquear UI; cancelar builds viejas.
- [ ] Merge a main solo con QA y build estable.

## Dependencias

1. Fase 1 (sesión + refill) es requisito de 2 y 4.
2. Fase 2 (arco + ventanas) es requisito de 5.
3. Fase 3 (feedback) necesita `styleKey`; puede ir en paralelo a 2.
4. Fase 4 depende de 1 y 2.
5. Fase 6 cierra cada fase, no solo al final.

## Regla de cierre

Cambio pequeño → tests de política/engine → build de rama + IPA → QA manual → marcar fase.

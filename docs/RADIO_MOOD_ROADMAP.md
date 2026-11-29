# Roadmap: radio con mood y control

Rama: `feat/radio-mood-controls` · base: main (0.15.1) · última build: 985.

Principio: la radio debe sentirse como **“más de esta canción, con sorpresas buenas, y que yo pueda afinar”**. Primero fidelidad al seed; después descubrimiento; nunca forzar novedad ni estancarse.

## Fase 0 — Base (hecha en 985)
- [x] `RadioTuning`: `discovery`, `artistVariety`, `energy`.
- [x] Controles en Queue: Familiar/Balanced/Explore, Focused/Balanced/Varied, Calm/Balanced/Energetic.
- [x] Lead-in de 6–8 canciones con intenciones fieles al seed.
- [x] Pesos de descubrimiento y variedad de artistas.
- [x] Energía aproximada por términos de mood (`party/dance` vs `chill/acoustic`).
- [x] Retune: reconstruye solo el futuro de la cola, conservando actual e historial.
- [x] Rama separada; no mergeada.

## Fase 1 — Aprender de la sesión (prioridad)
- [x] Detectar 2 skips manuales seguidos y corregir rumbo; mismo artista se suprime de la sesión.
- [x] Likes refuerzan artista; 2 likes seguidos bajan descubrimiento/variedad.
- [x] Skip temprano (<30 s) pesa más en el ajuste.
- [x] Auto-retune solo corre en sesión radio y con cooldown de 4 s.
- [~] Aviso “Ajustando la radio…” y motivo; falta botón Deshacer.
- [x] Tests de RadioFeedbackTracker (skips/likes/early/reset).
- [ ] QA: dos skips seguidos cambian las próximas 4–6 canciones.

## Fase 2 — Fidelidad real al seed
- [~] Perfil del seed: tags MusicBrainz para mood; falta BPM/energía de proveedor.
- [x] Lead-in ordena por score + afinidad de intención (familiar/álbum/género/popular).
- [x] Mood del seed por tags; se filtran party/romance opuestos en las primeras 8 (override si el usuario cambia energía).
- [ ] Energía real: BPM/energía de proveedor o análisis local (sin tocar ApoloEngine). Bloqueado: Spotify audio-features no disponible; Deezer por pista sería demasiadas requests.
- [~] Toggle Pure: desactiva afinidad/bandit/recent personales; falta co-escuchas reales.
- [x] Tests de RadioMood y RadioLeadInPolicy (mood, override, prioridad).

## Fase 3 — Descubrimiento y variedad
- [ ] Co-ocurrencia/co-escucha (ListenBrainz) como fuente de descubrimiento.
- [ ] Límite de repetición por artista/álbum/canción por sesión y por ventana temporal.
- [ ] Diversidad real: no loop de 5–6 artistas aunque el usuario no toque controles.
- [ ] Peso explícito familiar↔descubrir que afecte a las próximas 4–6 canciones.
- [ ] Tests de repetición, diversidad y ratio de descubrimiento.

## Fase 4 — Fluidez y UX
- [ ] Transiciones de energía graduales (no party→balada→party).
- [ ] Razón visible por canción: “Más de X”, “Mismo género”, “Descubrimiento”, “Deep cut”.
- [ ] Presets rápidos: “Quedarme aquí”, “Explorar un poco”, “Sorpréndeme”.
- [ ] Controles accesibles y persistentes durante la sesión; recordar últimos valores.
- [ ] Diagnóstico de radio: seed, tuning, fuentes y por qué se eligió cada canción.

## Fase 5 — Calidad y cierre
- [ ] Golden tests de cola completa con RNG sembrado.
- [ ] Simulación de sesiones (likes/skips) sin red.
- [ ] Medir: skip rate, repetición, ratio de artistas nuevos, tiempo hasta el primer skip.
- [ ] QA en dispositivo: salsa, reguetón, balada, rock, podcast/radio en vivo.
- [ ] Revisión de rendimiento: no bloquear UI al retunear; cancelar builds viejas.
- [ ] Merge a main solo después de QA y build estable.

## Regla de cada fase
1. Cambio pequeño y medible.
2. Tests de política/engine (sin red cuando sea posible).
3. Build de rama + IPA.
4. QA manual del flujo.
5. Solo entonces se marca la fase como cerrada.

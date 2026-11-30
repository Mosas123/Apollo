# Apollo Brain: roadmap

Rama: `feat/apollo-brain` · base: `feat/radio-v2` (se rebasa sobre `main` cuando Radio v2 entre).
Idea e investigación: `research/apollo-brain-algorithm.md` y `research/psychology-of-music-streaming.md` (Project).

## Principio

Un solo cerebro para toda la app: **un modelo del oyente, un motor de candidatas y un objetivo por pantalla**. Aprende de cómo escucha cada persona, saca conclusiones con el tiempo y las usa en todas partes. Así la app "me entiende" en la radio, en Home y en el autoplay.

### Reglas

1. **Todo en el iPhone.** Nada sale del dispositivo. "Borrar la memoria" lo reinicia todo.
2. **Aprende despacio y con límites.** Necesita varias sesiones antes de cambiar algo, nunca se pasa de los extremos que ya existen (Familiar ↔ Explorar) y sus conclusiones se desvanecen si el usuario cambia.
3. **Lo negativo es ley; lo positivo, una pista.** Un bloqueo bloquea en todas partes; un like empuja, con tope.
4. **Los números se esconden, las conclusiones no.** El diagnóstico técnico vive en un modo desarrollador secreto. Las conclusiones se podrán ver y corregir en palabras simples ("Tu sonido"), porque una caja negra genera desconfianza.
5. **Nunca mete cosas en lo del usuario.** Sus playlists, sus álbumes y su shuffle no se tocan sin permiso.
6. **No toca los motores.** ApoloEngine y mpv quedan fuera, como en Radio v2.
7. **Mismo método que Radio v2.** Políticas puras con tests, una fase por push, IPA de CI y QA en el iPhone.

## Arquitectura

```
PlaybackEventRecorder ─┐
RadioSession ──────────┼─▶ BrainSignals ─▶ ListenerModel (puro) ─▶ BrainStore (disco)
LikeStore / bloqueos ──┘                         │
                                                 ▼
             Radio · Home · Autoplay · Sorpréndeme · Búsqueda
                    (cada uno pide: Brain.recommend(objetivo))
```

- **`BrainSignals`**: la única puerta de entrada. Cada evento sabe de qué pantalla vino (radio, Home, búsqueda, biblioteca) y si cuenta para el perfil.
- **`ListenerModel`**: puro y con tests. Convierte señales en conclusiones.
- **`BrainStore`**: guarda el modelo en Application Support. Reemplaza con el tiempo a `TasteProfileStore` y `RadioMemoryStore`.

---

## Fase B0: base y modo desarrollador

**Estado:** implementada en local (`SecretTapCounter`, `developerMode`, `scripts/test-brain.sh`). Falta QA en el iPhone.

- Rama, roadmap y `scripts/test-brain.sh` conectado a CI.
- **Modo desarrollador secreto:** tocar 7 veces la versión en Ajustes → Acerca de lo activa o desactiva. Solo con él encendido aparece "Diagnóstico de la radio" (y después el del cerebro).

**Aceptación:** sin el modo desarrollador nadie ve el diagnóstico; con él, todo funciona igual que hoy.

## Fase B1: señales en un solo lugar

- `BrainSignals` recibe todo: reproducciones, completas, skips (tempranos o tardíos), likes, bloqueos, controles de la radio y su contexto (anillo de la canción, si era de la apertura, salto de energía, hora del día).
- Cada evento lleva su **superficie** (radio, Home, búsqueda, biblioteca, autoplay), para separar lo que el usuario eligió de lo que le recomendamos.
- **"Esto no cuenta"** a nivel de datos: sesiones o playlists marcadas (dormir, niños, fiesta) se reproducen igual pero no enseñan nada.

**Aceptación:** tests puros de la clasificación de cada evento.

## Fase B2: modelo del oyente v1

Conclusiones que se aprenden despacio, con tope y con desvanecimiento (vida media de un mes):

| Conclusión | Se aprende de | Rango |
|---|---|---|
| **Apetito de descubrimiento** | Likes y skips en canciones nuevas para el usuario (anillo de descubrimiento) frente a las conocidas | Familiar ↔ Explorar |
| **Apertura** | Skips tempranos en las primeras 5 canciones de cada radio | Normal ↔ Muy segura |
| **Hábitos con los controles** | Qué Variedad, Descubrimiento y Energía deja puestos | El valor más usado, si es claro |
| **Suavidad de energía** | Skips justo después de un salto de energía | Tolerancia 0.25 ↔ 0.15 |
| **Momentos** | Todo lo anterior por franja (mañana, tarde, noche, madrugada) y entre semana o fin de semana | Por franja, si hay datos suficientes |

- Mínimo de evidencia antes de cambiar algo (por ejemplo, 5 radios o 40 canciones).
- Diagnóstico del cerebro (solo con el modo desarrollador): cada conclusión, su valor, su evidencia y por qué.

**Aceptación:** simulaciones puras. Un oyente que salta todo lo nuevo termina en Familiar, uno que le da like a lo nuevo termina en Explorar, y con datos mezclados el modelo no se mueve.

## Fase B3: la radio aprende

La primera en usar el modelo es la radio:
- Empieza con el Descubrimiento y la Variedad que le van a ese usuario en ese momento del día.
- La apertura se vuelve más segura para quien salta mucho al inicio.
- La fluidez de energía se ajusta a su tolerancia.
- Los controles manuales siempre ganan durante la sesión, y también enseñan.

**Aceptación:** con un modelo neutro la radio se comporta exactamente como Radio v2; los cambios se ven en el diagnóstico.

## Fase B4: un solo motor y memoria contra la repetición

- `Brain.recommend(objetivo:)`: el pool de Radio v2 generalizado. `ForYouService`, `LocalDiscoveryService`, `DiscoveryService` y el Home de Spotify pasan a ser **fuentes** del motor, no recomendadores aparte.
- **Memoria de fatiga global:** una canción mostrada o puesta en una pantalla no se repite en otra el mismo día (Home, Daily Discover, Sorpréndeme, radio y autoplay).
- **Bloqueos de verdad:** un artista bloqueado no aparece en ninguna parte, tampoco como invitado.

## Fase B5: Home por objetivos

| Sección | Objetivo |
|---|---|
| Para ti ahora | Radios de un toque según el momento del día |
| Quick picks | Gratificación inmediata, casi todo conocido |
| Seguir escuchando | Continuidad pura, sin algoritmo |
| Favoritos olvidados | Lo que amabas y no escuchas hace meses |
| Descubrimiento semanal | Explorar con red: un tema por artista, cada uno explicado |
| Novedades de tus artistas | Feed completo y cronológico, sin relleno |

- Menos secciones y mejores; reordenar u ocultar; nada se reproduce solo al abrir.

## Fase B6: control y explicaciones

- Chip **"¿Por qué?"** en cada recomendación ("Porque te gustó X", "Se escucha junto a X", "Tu vibe de los viernes").
- Página **Tu sonido**: las conclusiones del modelo en palabras simples, con "más de esto", "menos de esto" y "quitar".
- Lista de bloqueos y ocultos, con Deshacer.
- **"Esto no cuenta"** en el menú de playlists y en la sesión.

## Fase B7: medir y autoajustar

- Métricas locales: aciertos de las primeras 5, tasa de skips tempranos, tiempo hasta el primer like, duración de sesión, repeticiones entre pantallas (meta: 0), fugas de bloqueos (meta: 0) y diversidad.
- Con esas métricas el cerebro ajusta sus propias perillas, dentro de los límites de B2.

## Después

Shuffle honesto (sin repetir hasta recorrer toda la lista), búsqueda que perdona errores y ordena por gusto, "Tu Apollo" (estadísticas todo el año), sugerencias de emisoras en vivo según el momento, mixtape offline (cuando ApoloEngine esté listo) y filtro de música hecha con IA si algún proveedor lo expone.

## Regla de cierre de cada fase

Cambio pequeño → tests puros → push → IPA de CI → QA en iPhone → marcar la fase.

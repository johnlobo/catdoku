# CATDOKU

Juego de puzles de lógica (familia Star Battle/Queens) para Amstrad CPC.

## Descripción
Catdoku es un juego de colocación de gatos en un tablero n×n dividido en regiones de color.
El objetivo: colocar n gatos, uno por región, fila y columna, sin que dos se toquen (ni en diagonal).

## Controles
- **Cursores**: mover el selector de casilla (esquinas blancas con sombra negra, visibles sobre cualquier región). Cuatro marcas amarillas fuera del tablero señalan su fila y su columna. Mantenido, repite a los 15 frames y luego cada 4.
- **RETURN**: poner un gato. Un gato no se puede quitar.
- **ESPACIO**: poner o quitar una X (casilla descartada). Sobre un gato no hace nada.
- **H**: pista (ver abajo). Un segundo H lleva el selector a la casilla, o pone la X en una pista de "probar y descartar".
- **ESC**: volver a la selección de nivel. La partida se guarda en `CATDOKU.SAV` y CONTINUAR la retoma.
- **M**: música sí/no, en cualquier pantalla (también la opción MUSICA del menú). Suena en los menús y con la partida parada; los efectos siguen sonando.

## Pistas
Las X son notas del jugador y nunca se comprueban: solo se comprueba un gato al ponerlo. La pista no avisa de una X mal puesta y razona como si esa X no estuviera (`h_marks` en `hint.s`), así que nunca señala una casilla falsa por culpa de ella.

H no da la solución: hace parpadear las casillas en las que hay algo que ver y lo explica en la franja de ayuda. Cada pista cuesta tiempo: la pista k de la partida suma 15·k segundos al reloj (15, 30, 45...; `HINT_COST_SECONDS`). El segundo H de una misma pista no cuenta como otra. Busca, por orden:

| Pista | Texto | Parpadea |
|---|---|---|
| Un gato descarta casillas sin X | UN GATO DESCARTA ESTAS CASILLAS | esas casillas |
| Una fila, columna o región con un solo sitio | SOLO QUEDA UN SITIO EN ESTA FILA (COLUMNA, REGION) | la unidad |
| k regiones (filas, columnas) caben en k filas o columnas (regiones), k = 1, 2, 3, y eso descarta casillas | ESTA REGION CABE EN UNA FILA, ESTAS 2 REGIONES CABEN EN 2 COLUMNAS... | esas unidades |
| Solo queda probar | UN GATO AQUI LLEVA A CONTRADICCION | la casilla a descartar |

Las casillas de la pista parpadean en negro, que se ve sobre todos los colores de región.

Un segundo H lleva el selector a la casilla de la pista (la única libre o un gato que falta) y, en la última, pone la X. Cualquier otra tecla termina la pista. `hint.s` implementa las reglas y `tests/hint_model.py` es su modelo en Python: las pruebas comparan las dos en estados aleatorios y en la resolución completa de niveles EXPERTO y MAESTRO. La pista más lenta tarda menos de medio segundo hasta 10x10 y unos 2 segundos en 11x11.

## Fin de partida
- **Victoria**: con los n gatos colocados aparece "NIVEL COMPLETADO!" con el tiempo y, debajo, "NUEVO RECORD!" si es el primero o mejora el récord, o "MEJOR:n" con el récord que se mantiene. El nivel queda completado y, si el tiempo es mejor, se guarda en `CATDOKU.SAV`. RETURN juega el nivel siguiente (también al cruzar de dificultad; tras el último, vuelve a la selección) y ESC vuelve a la selección de nivel.
- **Vida y gato equivocado**: cada partida empieza con 1 vida (tarjeta VIDAS del panel). El primer gato en una casilla que no es de la solución gasta la vida: la casilla recibe una X y una ventana avisa ("AHI NO HABIA GATO", "TE QUEDAN 0 VIDAS"); el reloj se para hasta pulsar una tecla. El segundo termina la partida ("AHI NO HABIA GATO", "FIN DE LA PARTIDA").
- **Tiempo**: cada dificultad tiene su límite (FACIL 1000 s, MEDIO 1500, DIFICIL 2000, EXPERTO 3000, MAESTRO 4000; `game_time_limits` en `game.s`). Al alcanzarlo la partida termina ("SE ACABO EL TIEMPO"). El reloj muestra hasta 4 cifras.

Cada nivel tiene una única solución que se obtiene por deducción, sin adivinar (ver `catdoku/doc/compendio-catdoku.md`).

## Menú
NUEVA PARTIDA, CONTINUAR, REGLAS (pantalla de reglas; RETURN abre desde ahí el tutorial), MARCA AUTO y MUSICA.

## Tutorial

Una lección por cada regla de los gatos, en un tablero de 5x5 y con las casillas que hay que probar parpadeando: un gato por color, uno por fila y columna, y dos gatos nunca se tocan. En cada una el jugador rompe la regla a propósito, los dos gatos se ponen en rojo y se explica por qué; después el juego tacha con X lo que esa regla descarta y el jugador pone un gato que sí vale. No hay reloj ni vidas, y suena como una partida: solo efectos.

Sale solo la primera vez que se elige NUEVA PARTIDA (antes de la selección de nivel) y se puede repetir desde REGLAS. ESC lo salta. El bit 5 del byte de versión de `CATDOKU.SAV` recuerda que ya se vio; borrar el progreso no lo olvida. La compilación sin disco (APK) no lo puede recordar al cerrar la app. Los pasos están en `tut_steps` (`tutorial.s`) y siguen el guion de CatDokuApp (`src/core/tutorial.ts`).

- **NUEVA PARTIDA**: si hay niveles completados o una partida guardada, pide confirmación ("BORRAR TODO EL PROGRESO?", RETURN sí, ESC no) y borra de `CATDOKU.SAV` la partida guardada, los niveles completados y los mejores tiempos (MARCA AUTO se conserva). Después abre la selección en el primer nivel. Sin progreso no pregunta.
- **CONTINUAR**: retoma la partida que se dejó con ESC (gatos, X y tiempo). Si no hay ninguna, abre la selección en el primer nivel no completado. Sale en gris y el cursor la salta mientras no haya ni partida guardada ni niveles completados.

Solo se guarda una partida: la de la última salida con ESC. Se borra al completar o perder ese nivel, al agotarse su tiempo y con NUEVA PARTIDA.

## Tablero
El tablero se centra a la izquierda, en los píxeles 4..121, y a la derecha queda el panel. Las casillas tienen tres tamaños (`board_layout` en `board.s`, `cell_sprites` en `game.s`):

| Tablero | Casilla | Bytes x líneas |
|---|---|---|
| 5x5 y 6x6 | 16x16 píxeles | 8 x 16 |
| 7x7 a 9x9 (`CELL_MID_N`) | 12x16 | 6 x 16 |
| 10x10 y 11x11 (`CELL_SMALL_N`) | 10x12 | 5 x 12 |

En modo 0 los píxeles son más anchos que altos, así que las casillas más estrechas se ven más cuadradas. El gato, la X, sus fotogramas y las esquinas del cursor tienen una versión por tamaño. `board_cell_xy` da la posición de cada casilla. Entre casillas de la misma región la separación toma el color de la región con una pintita de 2 píxeles en el centro (gris, y blanca en la región gris); entre regiones distintas es negra. El cursor son cuatro esquinas blancas con sombra negra dentro de la casilla, y cuatro marcas amarillas fuera del tablero señalan su fila y su columna. Un marco rosa, con una línea negra por dentro, rodea el tablero. El tutorial centra su tablero en toda la pantalla (`board_layout_full`).

## Gráficos
El estilo es el de CatDokuApp, la versión para móvil, adaptado a la pantalla apaisada del CPC: fondo morado, tarjetas violetas con las esquinas redondeadas, la tarjeta elegida en amarillo y regiones en colores pastel. `docs/pantallas.png` muestra las pantallas tal como salen en el emulador. Todos los textos están en español (la fuente no tiene tildes ni Ñ).

- **Menú:** título, dibujo de los dos gatos sobre el cojín a la izquierda y las cinco opciones en tarjetas a la derecha.
- **Partida:** arriba a la izquierda la dificultad y el número del nivel (doble altura); a la derecha el tamaño del tablero y el panel: VIDAS (corazón y vidas), TIEMPO (segundos a doble altura), MEJOR (récord del nivel o "--"), PISTA (tarjeta amarilla con los segundos que sumará la siguiente pista) y las teclas. La franja de abajo muestra el texto de las pistas.
- **Ventanas** (vida perdida, fin de partida, GUARDANDO): tarjeta violeta con borde amarillo.

- `assets/src/ui_menu.png`, `ui_levels.png`, `ui_game.png`, `ui_plain.png`: fondos de 160x200, sin lo que dibuja el código (opciones del menú, dificultad, nivel elegido, MEJOR, valores del panel, textos de ayuda, tablero). Se guardan como volcados de pantalla comprimidos con ZX7B (1,9 KB los cuatro) y se descomprimen directamente en la memoria de vídeo.
- `assets/src/font.png`: fuente de 3x6 píxeles por carácter (ASCII 32..95).
- `assets/src/sprites.png` (16x16), `sprites_mid.png` (12x16) y `sprites_small.png` (10x12): gato, X, gato con los ojos cerrados y gato saltando.
- `assets/palette.json`: la paleta, copiada también en `main.s` (colores hardware) y en `save.s` (colores firmware mientras AMSDOS escribe); una prueba comprueba que coinciden. Las tintas tienen nombre de color (`PEN_PURPLE`...) y de papel (`PEN_BG`, `PEN_CARD`, `PEN_ACCENT`, `PEN_TEXT`, `PEN_TEXT2`, `PEN_DONE`) en `common.inc`.
- Borde negro desde la primera instrucción (`main.s` llama a SCR SET BORDER con el firmware aún activo) y también mientras AMSDOS escribe (último color de `save_palette_fw`).
- `ui.s`: fondos, rectángulos y tarjetas con precisión de píxel, texto con la fuente 3x6 (y a doble altura, 3x12, con `ui_text_big` / `ui_text_in_big`: cada fila dos veces) y la franja de ayuda. Los títulos en caja (REGLAS, NIVEL COMPLETADO!, SE ACABO EL TIEMPO, BORRAR TODO EL PROGRESO?) van a doble altura.
- **Memoria:** el programa debe acabar por debajo de 0xA67B, donde empiezan los datos de AMSDOS. La tabla de niveles guarda 3 bytes por nivel (fin del nivel comprimido y tamaño descomprimido) y la ventana GUARDANDO solo guarda el fondo de 24 bytes x 14 líneas.

`generated/catdoku_ui.s` se genera con `scripts/gen_ui.py` (`--check` falla si cambiaría).

## Animaciones
- **Gatos que parpadean:** en la partida, cada 2 a 4,5 segundos un gato ya colocado, elegido al azar, cierra los ojos 8 frames (`_game_anim_blink`). No ocurre mientras parpadea una pista.
- **Escaparate del menú:** cada 2,5 a 5 segundos parpadea uno de los dos gatos del dibujo (`_menu_anim`). Cada estado del ojo es una tabla de rectángulos; la de ojos abiertos devuelve exactamente los píxeles del fondo.
- **Ola al ganar:** al poner el último gato, los gatos saltan uno tras otro en orden de lectura (`STATE_WAVE`, `game_wave_update`: un gato cada 3 frames, 6 frames arriba). Después vienen el guardado y "NIVEL COMPLETADO!". El reloj ya está parado.
- Los fotogramas (ojos cerrados y salto) están en `assets/src/sprites.png`, `sprites_mid.png` y `sprites_small.png`, junto al gato y la X. `game_rand` es un generador `x*5+1`; para elegir el gato del menú se usa su bit alto, porque el bajo alterna.
- `catdoku_anim_hold = 1` impide que empiecen parpadeos nuevos. Lo usan las pruebas para tomar capturas fijas.

## MUSICA
La canción y los efectos son los de CatDokuApp, la versión para móvil.

- **Canción:** suena en los menús y con la partida parada (vida perdida, fin de partida, tiempo agotado y nivel completado), siempre desde el principio. Mientras se juega solo suenan los efectos. `music_update` hace el cambio en cada frame según `game_state`, y espera a que acabe el efecto que esté sonando.
- **Efectos** (`SFX_*` en `common.inc`): gato, X, quitar X, pista, gato equivocado, victoria, derrota (fin de partida y tiempo agotado) y un tic en cada uno de los últimos 10 segundos. Se tocan con `music_sfx`. El reproductor los numera desde 1: el 0 no es un efecto.
- **MUSICA:** la opción del menú principal (RETURN la activa o desactiva y la guarda en `CATDOKU.SAV`) y la tecla M, en cualquier pantalla, apagan la canción; lo que cambia M se guarda con la siguiente escritura del fichero. El reproductor AKG toca música y efectos juntos, así que sin canción sigue funcionando con `catdoku_silence`, una canción de pistas vacías (`music.s`): los efectos siguen sonando.
- **Cambiarlos:** `assets/audio/` tiene los ficheros de Arkos Tracker 3 y `generated/catdoku_music.s` y `catdoku_sfx.s` son su exportación. Los cuatro salen de `music/cpc/` de CatDokuApp (`npm run music`) y se copian sin tocar. Si cambia la duración o el orden de los efectos, hay que actualizar `music_sfx_table` y `SFX_*`; un test lo comprueba.

## MARCA AUTO
Opción del menú principal (RETURN la activa o desactiva; se guarda en `CATDOKU.SAV`). Al poner un gato correcto, marca con X las casillas vacías de su fila, su columna, su región y sus 8 vecinas.

## Estructura del proyecto
- `main.s` - Punto de entrada y máquina de estados
- `menu.s` - Menú principal y selección de nivel
- `game.s` - Bucle de juego, temporizador, render
- `board.s` - Lógica del tablero
- `save.s` - Guardado/carga de progreso
- `ui.s` - Fondos, tarjetas y texto
- `hint.s` - Pistas (modelo de referencia en `tests/hint_model.py`)
- `common.inc` - Constantes y definiciones compartidas
- `music.s` - Canción, silencio y efectos
- `tutorial.s` - Tutorial de las tres reglas
- `assets/` - Sprites, fondos, fuente (PNG), paleta y sonido (Arkos Tracker 3)
- `generated/` - Niveles y fondos comprimidos, fuente, música y efectos
- `docs/pantallas.png` - Las pantallas en el emulador

## Compilación
```sh
glasnost build
glasnost run
glasnost test      # integridad del proyecto y compilación
```

## Android (APK)
`scripts/build_apk.py` genera `build/catdoku.apk` con el exportador Android de CPCtelera (RVMEngine): mete una instantánea (SNA) del juego en la app de RVMEngine, cambia nombre (Catdoku), identificador (`com.cpctelera.rvmengine.catdoku`) y versión, la alinea y la firma.

```sh
python3 scripts/build_apk.py --accept-license            # la primera vez: muestra y registra la licencia
python3 scripts/build_apk.py --version-code 2 --version-name 1.1
```

- **Sin disco:** una instantánea arranca sin disco, así que el APK usa la compilación con `CATDOKU_NO_DISK = 1` (`common.inc`): no lee ni escribe `CATDOKU.SAV` y el progreso dura mientras la app está abierta. La de DSK/CDT no cambia.
- **Controles táctiles** (`assets/conf.json` del APK): cruceta = cursores, A = RETURN (gato), B = ESPACIO (X), X = H (pista), Y = M (música), START = RETURN, SELECT = ESC.
- **Requisitos:** Java (`java` en el PATH). El `zipalign32` del exportador es de 32 bits; el script alinea en Python.
- **Licencia del exportador** (`tools/android/LICENSE` de CPCtelera): solo software propio, distribución no comercial, sin quitar los logos de CPCtelera y RVMEngine de la pantalla de inicio. `--accept-license` la muestra y la registra en la instalación de CPCtelera, como hace el exportador.
- **Firma:** la clave está fuera del repositorio, en `~/.catdoku/catdoku-android.jks` (contraseña en `catdoku-android.pass`, modo 600, o en `CATDOKU_KEYSTORE_PASS`). Se crea la primera vez. Guarda una copia: una actualización de la app debe firmarse con la misma clave.

## Pruebas
`tests/test_catdoku.py` contiene comprobaciones en el host (tabla de niveles, constantes, las tres copias de la paleta, `generated/catdoku_ui.s` al día) y partidas automáticas en BluePixel headless: menú y selección de nivel iguales píxel a píxel a sus fondos fuera de lo que dibuja el código, el panel de la partida (vidas, tiempo a doble altura, récord, coste de la pista y nombre del nivel), la huella que sigue a la selección, niveles completados en verde solo en su dificultad, pistas iguales al modelo, segundo H, ESC y CONTINUAR con la partida guardada, olvidarla al perder, la migración de la versión 2, MARCA AUTO, guardado tras reiniciar, reglas, repetición de cursor, los tres tamaños de casilla y el centrado de los siete tamaños de tablero, las pintitas de cada región, NUEVA PARTIDA/CONTINUAR, la migración de un `CATDOKU.SAV` de versión 1, el reloj (4 cifras, sin desbordar el contador de frames de 16 bits), el límite de tiempo de cada dificultad, la pantalla de victoria (NUEVO RECORD!/MEJOR:n, RETURN al nivel siguiente, ESC a la selección), el selector (sombra y marcas) y los títulos a doble altura, la vida (ventana, X, reloj parado, segundo fallo), el coste de las pistas (15, 30, 45), las vidas y pistas de la partida guardada la migración de la versión 3, la renumeración a 160 niveles de la versión 4, la tecla M y la opción MUSICA (silencio con la música apagada y efectos que siguen sonando, leído del audio del emulador), la canción en los menús y con la partida parada, el silencio al jugar, los efectos y su duración, el reloj de los últimos 10 segundos y la melodía de victoria entera antes de guardar. Las animaciones: parpadeo de un gato colocado (16x16 y 10x12) y vuelta a los ojos abiertos, parpadeo de los dos gatos del menú con el fondo intacto después, y la ola al ganar (cada gato sube y baja en su frame, en orden de lectura, con el reloj parado). El tutorial: los siete pasos (casillas que parpadean, X, gatos en rojo), que sale una sola vez, saltarlo y repetirlo desde REGLAS. También: la compilación sin disco arranca desde una instantánea en un CPC 464 sin disco (menú, borde negro, ESC, CONTINUAR), el zipalign en Python y, con Java y la licencia aceptada, el APK (instantánea, teclas táctiles, identificador, firma verificada).

```sh
python3 -m unittest discover -s tests -v
```

Las pruebas con emulador se saltan si no encuentran BluePixel. Por defecto lo buscan junto a GlasnostFWK (`../BluePixel`); también aceptan `GLASNOST_ROOT`, `BLUEPIXEL_HEADLESS` y `BLUEPIXEL_ROMS`. El proyecto debe estar en una carpeta llamada `catdoku`, porque `glasnost build` lo exige. Con `CATDOKU_SLOW=1` también se regeneran los 200 niveles y se comparan con los del repositorio (unos 20 minutos en 6 núcleos, casi todo MAESTRO 11x11).

## Niveles
200 niveles pregenerados: 40 por dificultad. FACIL son 20 de 5x5 y luego 20 de 6x6; MEDIO 7x7, DIFICIL 8x8 y EXPERTO 9x9; MAESTRO 20 de 10x10 y luego 20 de 11x11. Las regiones 10 y 11 de los 11x11 usan las tintas 14 (verde lima) y 15 (azul pastel).
El progreso se guarda en `CATDOKU.SAV` en el DSK (versión 6: cabecera con las opciones MARCA AUTO y MUSICA y si ya se vio el tutorial, partida guardada de 126 bytes, con hasta 121 casillas, sus vidas y pistas usadas, y un registro de 5 bytes por nivel completado). Un fichero de la versión 5 (81 casillas) se pasa a la nueva disposición al cargarlo, sin perder nada. Los ficheros de las versiones 2 a 4 numeraban 200 niveles: al cargarlos, los niveles que siguen en el juego conservan su récord con su nuevo número y los 40 que salieron se olvidan (también la partida guardada si era de uno de ellos). Un fichero de la versión 3 conserva su partida guardada, que recibe 1 vida y 0 pistas. Uno de la versión 1 (los niveles anteriores a esta curva) pierde los niveles completados y los tiempos, porque se refieren a otros tableros, y conserva MARCA AUTO.

Técnica más difícil que necesita cada nivel (T1 casillas forzadas, T2 y T3 palomar con una o con dos o tres unidades, T4 probar y descartar):

| Dificultad | Tablero | Técnica | Usos de T4 |
|---|---|---|---|
| FACIL (niveles 1-20) | 5x5 | T1-T2 | 0 |
| FACIL (niveles 21-40) | 6x6 | T2-T3 | 0 |
| MEDIO | 7x7 | T3 | 0 |
| DIFICIL | 8x8 | T4 | 1-10 |
| EXPERTO | 9x9 | T4 | 11 o más |
| MAESTRO (niveles 1-20) | 10x10 | T4 | 11 o más |
| MAESTRO (niveles 21-40) | 11x11 | T4 | 11 o más |

El generador produce 40 tableros de cada tamaño y los ordena de más fácil a más difícil (primero por usos de T4, luego por técnica y luego por número de pasos). De los de 5x5 y 6x6 se queda uno de cada dos (`KEEP_HALF`), así que FACIL conserva la curva entera de cada tamaño. MAESTRO genera 20 de cada tamaño.

El generador de referencia sortea particiones y se queda con la primera de solución única; desde 10x10 eso casi nunca ocurre (ninguna de 400 en las pruebas). Para MAESTRO el script repara la partición (`repair_partition`): mientras haya una segunda solución, una casilla que esa solución usa (y la buena no) pasa a una región vecina, lo que la rompe; si ninguna casilla puede moverse, empieza con otra partición. Todo con semillas fijas, así que el resultado sigue siendo reproducible.

`generated/catdoku_levels.s` se genera con `scripts/gen_catdoku_levels.py`. Ese script importa `catdoku/doc/generador_catdoku.py`, la implementación de referencia del compendio, acepta cada tablero con las bandas de la tabla (`BANDS`) en lugar de las del compendio, usa semillas fijas y comprime cada nivel con `zx7b`. El resultado es reproducible (algo más de un minuto):

```sh
python3 scripts/gen_catdoku_levels.py           # reescribe generated/catdoku_levels.s
python3 scripts/gen_catdoku_levels.py --check   # falla si cambiaría
```

`zx7b` se toma de `ZX7B`, de `CPCT_PATH` o de `glasnost path`.

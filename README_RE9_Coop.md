# RE9 Co-op (Online) — v0.17.2

> ## ⚠️ Versión modificada / Modified version
>
> **ES:** Esto es una **modificación no oficial** del mod **RE9 Co-op (Online) v0.17.2**, cuyo autor original es **haisuts** ([GitHub](https://github.com/haisuts/re9-coop-online) · [Nexus Mods #3351](https://www.nexusmods.com/residentevilrequiem/mods/3351)). Todo el crédito del mod original es de su autor. Los cambios de esta versión no son del autor original: no le reportes a él los problemas de esta versión.
>
> **EN:** This is an **unofficial modification** of **RE9 Co-op (Online) v0.17.2** by **haisuts** ([GitHub](https://github.com/haisuts/re9-coop-online) · [Nexus Mods #3351](https://www.nexusmods.com/residentevilrequiem/mods/3351)). All credit for the original mod goes to its author. The changes below are not theirs: please don't report issues with this version to the original author.
>
> **Cambios respecto al original / Changes from the original** (`reframework/autorun/re9coop_main.lua`):
> - **Puertas / Doors:** solo el host manda el estado inicial de las puertas (antes se abrían solas al volver de una carga); un choque con una puerta que mueve el compañero ya no se toma como empuje propio (puertas que iban y venían); si ambos mueven la misma puerta gana el host; envío a 30 Hz y giro hasta 720°/s (menos lag); el estado de puertas se limpia en cada carga.
> - **Enemigos / Enemies:** un enemigo que el compañero ya mató no se reasigna al otro jugador ni recupera su IA (seguía vivo y atacando en un solo juego); un aviso de muerte ya no se ignora durante un cambio de dueño.
> - **Loot:** por defecto cada jugador tiene su propia copia de munición, curas, materiales y drops de enemigos (`pickups_for_both = true`); el enemigo sigue siendo uno solo para ambos.
>
> - **Enemigos (2):** un enemigo sin spawn control conocido ahora también muere en el juego del compañero (antes quedaba vivo en uno solo).
> - **Crash / sonido / Crash / sound:** los enemigos del compañero solo tienen copia en tu juego si están a menos de 35 m de vos (se quitan pasados 45 m; los jefes no). Antes, con el compañero más adelante, tu juego creaba y actualizaba sus enemigos en zonas no cargadas (ambos juegos crasheaban con `c0000005`) y se oían sus zombies de lejos. Los disparos y pasos del compañero tampoco se oyen si está a más de 40 m.
> - **Crash en el menú / Title menu crash:** los textos del menú principal solo se escriben con el menú listo y cuando cambian; al darle Continue / Cargar / Nueva partida se dejan de tocar (antes se escribían cada frame y el juego crasheaba al destruir el menú).
> - **Estabilidad (revisión completa / full crash audit, mod5):**
>   - El invitado ya no libera, en cada guardado del host, objetos que el juego sigue usando (estáticos del juego y partes del mundo restaurado): causa probable de los crashes "de la nada".
>   - ~~Al restaurar el mundo del host ya no se escribe null sobre contenedores que este juego no pudo recrear.~~ Revertido en mod10: cortaba la carga del mundo del host (el invitado arrancaba de cero).
>   - Copias de enemigos del compañero: no se despiertan ni se fuerzan a actualizar en zonas no cargadas, el juego las puede dormir (out-of-area activo), no se matan dormidas, y si no se pueden guardar recuperan su IA.
>   - Cambio de personaje Leon/Grace **desactivado** por defecto (`char_swap` en la config): activaba capítulos enteros del juego y armaba a mano el contexto del jugador.
>   - Escenas: solo se copia la cinemática del compañero si está a menos de 30 m.
>   - Pantallas de carga: se vacían todas las cachés de objetos de escena (articulaciones, NPCs, triggers, controlador de suelo, iconos).
>   - Botones del menú Insert y Cargar / Nueva partida del lobby se ejecutan dentro del ciclo del juego.
>   - Sonidos del cuerpo del compañero se reproducen en su posición (no pegados a su objeto); arma del compañero ya no escribe en articulaciones viejas; caché de articulaciones de enemigos expira a los 2 s; referencias de menú de inventario y de puertas retenidas.
>   - Diagnóstico: `reframework/data/re9coop_debug.log` registra por qué una puerta deja de seguir al compañero y los intentos de matar enemigos que el compañero mató.
> - **Puzzles congelados / Frozen in puzzles (mod6):** el mod ya no "desbloquea" solo el control tras 30 s fuera de una transición (sacaba al jugador de puzzles largos, como los átomos, y quedaba congelado con los controles del puzzle en pantalla; ahora solo avisa a los 2 min). Los cambios de puzzles del compañero esperan a que termines tu interacción.
> - **Estado final de puzzles / Final gimmick state (mod7):** un cambio de un puzzle/objeto que llegaba a menos de 0,5 s del anterior se perdía para siempre; ahora se reenvía. Al salir el compañero de un puzzle, tu copia queda en el estado final y no "en uso".
> - **Unirse / Joining (mod8):** corregido un error de mod4: al arrancar desde el lobby el menú principal no se restauraba, el juego ignoraba el "Continuar" con el mundo del host y el invitado arrancaba de cero lejos y congelado.
> - **Control bloqueado / Locked controls (mod9):** vuelve el desbloqueo automático del original (8 s tras una transición, 30 s fuera de ella) para bloqueos que no son tuyos (pasos de historia del compañero, unirse). Solo se respeta el bloqueo que empieza justo cuando usaste algo a menos de 4 m (tu puzzle u objeto).
> - **Unirse sin arranque de cero / No fresh-start fallback (mod11):** si el mundo del host no llega o no carga, el invitado lo pide y lo carga de nuevo (hasta 5 veces) en vez de arrancar de cero en el capítulo (lejos y congelado). Si aun así no carga, se queda en el menú y avisa.
> - **Puertas con llave / Unlocked doors (mod12):** lo que el compañero abre o desbloquea en una zona que vos no tenés cargada (lejos) ya no se pierde: se guarda y se aplica cuando llegás. Antes la puerta seguía cerrada para el otro y había que teletransportarse.
> - **Objetos clave / Key items (mod13):** un objeto clave (llave, objeto de puzzle) que agarra uno le llega también al otro. El inventario del invitado se guarda a los 5 s de cada cambio (antes cada 2 min), así una desconexión no lo pierde.
> - **Congelado al usar objetos / Frozen after placing items (mod14-15):** "Recover a lost key item" (deja el objeto a tus pies para agarrarlo). Los pasos de historia y cambios de objetos del compañero esperan mientras estás en una interacción o cinemática (antes movían la historia en medio del evento y quedabas congelado).
> - **Destrabar la historia / Unstick the story (mod15-16):** botones "Take my partner's story progress" (copia hacia adelante los pasos de historia del compañero) y "Play a cutscene again" (reproduce una cinemática que vio cualquiera de los dos y no se dio en tu juego; se guardan en `re9coop_cutscenes.json`).
> - **Rehacer cerradura / Redo a lock (mod17):** "Redo a lock/slot next to me" vuelve a cerrar una cerradura o ranura cercana para usar el objeto de nuevo y que el juego haga su escena. "Open" lo deshace (mod18).
> - **Escenas congeladas / Frozen scenes (mod20):** las muertes y el daño de enemigos que llegan del compañero esperan mientras se juega cualquier evento del juego (no solo cinemáticas) o tu jugador está ocupado. Un zombi muerto en medio de una escena rompía la escena (congelada) o crasheaba.
> - **Zombis invisibles / desincronizados (mod21):** un enemigo ya no cambia de "dueño" (el juego que lo controla) cada 1-2 s: lo mantiene al menos 8 s, el otro tiene que estar 6 m más cerca (antes 3) y un aviso de red atrasado ya no cuenta como "se fue" (mod22: si el aviso entero del compañero llega tarde, nadie cambia de dueño). Cada cambio lo escondía en un juego y lo despertaba en el otro.
> - **Cinemáticas juntos / Cutscenes together (mod23):** si el compañero empieza una cinemática de historia y estás lejos, te lleva junto a él y la ves también (opción en el menú). **Puertas:** una puerta que nunca tocaste ("primer toque") ahora sigue al compañero en vez de quedar cerrada para vos.
> - **Revisión completa / Full review (mod24):** zombis que el juego dormía quedaban invisibles para siempre (ahora se despiertan cerca tuyo); el daño del compañero ya no se pierde fuera de cinemáticas reales (agarrado, eventos); los desbloqueos lejanos de mod12 ahora sí se aplican; la espera de historia solo en interacciones tuyas (máx. 30 s, evitaba un bloqueo mutuo); un enemigo cuyo dueño lo perdió cambia enseguida; la escena compartida espera a que cargue la zona; los objetos clave ya no se duplican (cada uno agarra el suyo).
> - **Armas y disparos del compañero / Partner weapons & shots (mod25):** en primera persona el arma del compañero ya se manda (antes su copia no tenía arma); armas cuyo modelo está en un sub-objeto ahora se ven; los disparos usan el sonido de tu copia de esa misma arma si la llevás.
> - **Cinemática cortada / Cut-off cutscene (mod26):** la cinemática del compañero ya no se corta al segundo en tu pantalla (la protección contra repetidas la confundía con una repetición).
> - **Disparos del compañero más bajos / Quieter partner shots (mod27):** se escuchan como a 8 m de distancia como mínimo (más bajos que los tuyos), desde su dirección.
> - **Zombis sincronizados / Zombie sync (mod28):** revertido un cambio de mod2 que dejaba al juego dormir las copias de los zombis del compañero (quedaban invisibles y cambiaban de dueño cada pocos segundos). Como el original, salvo que a más de 45 m no se copian.
> - **Manos del compañero / Partner's hands (mod29):** en primera persona el cuerpo que ve el otro completa las piezas que el juego saca (manos) con las vistas en tercera persona.
> - **Pantalla negra al cambiar de vista / Black screen on view switch (mod30):** si la pantalla queda oscura 4 s después de cambiar primera/tercera persona en partida, se vuelve a aclarar.
> - **Zombis que resucitan / Zombies coming back (mod31):** un zombi que mató el compañero ya no se da por muerto sin morir en tu juego (antes, tras 8 intentos); y la lista de muertos del compañero se guarda por capítulo (3 h), así una carga no los revive.
> - **El host controla los enemigos / Host runs enemies (mod32):** el juego del host controla todo enemigo que tenga cargado mientras su jugador esté en pie; el invitado solo los que el host no tiene. Se terminan los cambios de dueño constantes (opción en el menú).
> - **Cinemáticas al llegar / Cutscenes on arrival (mod33):** si el compañero vio una escena y estabas lejos, se te reproduce cuando llegás a ese lugar (20 m, hasta 15 min). El traslado automático de mod23 queda apagado por defecto.
> - **Corrección automática / Auto-correction (mod34):** el chequeo de sincronización corre cada 90 s (antes 5 min) y además corrige los zombis: los muertos en el juego del host mueren en el del invitado.
> - **Dar objetos / Give items (mod35):** "Give to partner (from here)" en el menú del mod (Insert), por si la opción no aparece en el inventario del juego; el log anota por qué no aparece.
> - **Regalos visibles / Gifts seen by both (mod36):** lo que das al compañero ahora aparece también en su juego (antes solo lo veía quien lo daba) y desaparece de los dos pisos cuando alguien lo agarra.
> - **Enemigos estables / Steady enemies (mod37):**
>   - Vuelve el reparto por cercanía (mod32 queda como opción, apagada): la IA de un zombi solo persigue al jugador del juego que lo controla. Un enemigo nuevo empieza siendo del host; pasa al invitado solo cuando está 6 m más cerca de él.
>   - Un enemigo que recibís de tu compañero ya no lo guarda ni lo duerme tu juego mientras estés a menos de 30 m (era el "guest gone": desaparecía y volvía al host cada pocos segundos).
>   - Una copia oculta que pasa a ser tuya vuelve a verse (zombis invisibles que pegaban).
>   - La copia espera 2,5 s sin datos del dueño antes de guardarse (antes 1 s, cortaba los traspasos).
>   - El reporte de presencia manda primero los más cercanos y los propios, hasta 120.
>   - El chequeo de sincronización también mata en el host los zombis que el invitado mató.
>   - **Bug del original:** un zombi que aparecía en los dos juegos a la vez (al entrar juntos a una sala o tras una pantalla de carga) quedaba controlado por los dos: dos zombis distintos, uno en cada juego. Ahora el host le avisa siempre al invitado de quién es cada enemigo.
> - **Daño compartido / Shared damage (mod38):** un golpe que llega cuando el enemigo acaba de cambiar de dueño se pasa al nuevo dueño (antes se perdía); hasta 256 golpes por cuadro (antes 64, una escopeta contra un grupo pasaba el límite).
> - **Revisión a fondo / Hardening (mod39):**
>   - Enemigos sin control de aparición (oleadas, scripts) ahora también son copia del compañero: antes cada juego corría su propio zombi.
>   - Un enemigo que fue copia (oculto, sin IA) y pasa a ser tuyo recupera la IA y se ve; uno cuyo contexto se recrea vuelve a ser copia sin tocar el objeto viejo.
>   - Un zombi muerto en tu juego no vuelve a aparecer por el stream del dueño (se le avisa al dueño que está muerto).
>   - La lista de muertos se guarda antes de cada pantalla de carga y se reenvía cuando el compañero carga; quién controla qué se reenvía al volver.
>   - Matar a distancia ya no despierta enemigos de zonas no cargadas (riesgo de crash); copias no se protegen durante escenas.
>   - Un golpe en vuelo durante un traspaso llega al nuevo dueño; vida 0 desconocida ya no mata al recibir un enemigo.
>   - El chequeo de sincronización no reenvía mecanismos mientras los cambios del compañero esperan aplicarse (cerraba de nuevo una puerta abierta con llave).
>   - Una escena del compañero que llega mientras otra se reproduce espera (hasta 3 min) en vez de perderse.
>   - Regalos: se copia un objeto real del inventario (antes a veces un arma) y no se libera antes de tiempo.
>   - Llaves: tras una carga o al restaurar tu inventario no se mandan llaves viejas al compañero.
>   - **Jugador re-detectado cada 0,5 s (visto en el log):** el capítulo "real" del cambio de personaje se usaba siempre; ahora solo con el personaje cambiado, y una re-detección del mismo objeto cada 5 s como máximo. Causaba parpadeo del compañero y reenvío de todo el mundo.
>   - Sin crash por contenedores de sonido viejos tras una carga; articulaciones leídas de forma segura; el estado "muerto" se limpia si el juego te revive en el mismo objeto.
> - **Disparos del compañero / Partner's shots (mod40):** se envían los disparos de cualquier pieza del arma (ametralladoras, primera persona), no solo de un objeto; y un arma que vos no tenés (sin sus sonidos cargados) suena con el disparo de tu arma en vez de quedar muda.
> - **Segunda revisión a fondo / Hardening 2 (mod41):**
>   - Al cambiar de cámara (el cuerpo se rearma) los zombis y NPCs copia recuperan su IA: quedaban congelados toda la escena. El ícono "Give a hand" se cierra en vez de quedar en pantalla.
>   - Si el compañero se va, los zombis que eran copia ocultos vuelven a verse y a moverse.
>   - Tras tu muerte y reintento, la lista guardada de muertes del compañero se borra (los enemigos vuelven con el mundo, ya no mueren solos).
>   - El "no morir" y la invencibilidad se limpian si el juego reutiliza tu vida tras un reintento.
>   - Un salto de capítulo que el juego ignora ya no te deja congelado 60 s para el compañero (15 s).
>   - Una caja de objetos ilegible ya no frena toda la sincronización del baúl.
>   - Menos trabajo por disparo del compañero, sonido de respaldo seguro al cambiar de arma, sin re-detección retenida con articulaciones viejas.
> - **Red y entrada / Network & join (mod42):**
>   - Los mensajes que deben llegar (puertas, objetos, historia, llaves, dueños y muertes de enemigos) se reintentan en orden si Steam los rechaza (cola llena mientras el host manda su mundo tras guardar). Antes se perdían para siempre.
>   - El envío del mundo va más despacio, espera los reintentos y se corta si el compañero se fue.
>   - Tras varios game over, el invitado ya no carga su propia partida por error (contadores de carga reiniciados).
>   - Un mundo nuevo que llega durante una carga espera a que termine (no se mezclan dos).
>   - El host no manda su mundo mientras todavía está cargando.
>   - Un mundo lento ya no se reinicia para siempre.
>   - Versión distinta entre jugadores: aviso rojo en pantalla.
> - **Desconexiones / Disconnects (mod43):**
>   - **Se cae el host:** el invitado ya no se convierte en host (antes guardaba su id como host y se quedaba en el lobby abandonado mientras el host volvía en otro: nunca se reencontraban). Sale y busca al host real durante 15 min. Si el host apretó Leave, la sesión termina.
>   - **Corte corto:** al volver tras más de 10 s sin datos, el host reenvía el capítulo (historia, mecanismos, baúl, muertos, dueños de enemigos).
>   - **Enemigos del que se cortó:** el host los controla con la vida que tenían, en vez de guardarlos (zombis y bosses desaparecían en medio de la pelea).
>   - **Caído y el compañero se va:** te levantás solo con poca vida, en vez de game over (que recargaba la última partida del host).
>   - **Al volver:** se reciben de nuevo todas las sincronizaciones completas (antes quedaban bloqueadas toda la escena); el invitado pide el mundo actual del host; el baúl ya no borra lo que el invitado guardó; no se mandan llaves agarradas estando solo; el inventario se sigue guardando mientras estás desconectado.
>   - La cola de reintentos se compacta sin perder mensajes.
> - **Crash al matar / Crash on kill, historia trabada / stuck story (mod44):**
>   - Los golpes y muertes de enemigos que llegan del compañero (y aparecer / guardar sus copias) se aplican dentro del ciclo del juego, como el resto de los cambios del mundo. Antes, matar a un zombi armado (`Cp_B000`) soltaba el arma en mal momento y el juego crasheaba (`c0000005`).
>   - Un paso de historia que dio el juego del invitado y nunca llegó al del host ahora lo toma el host (solo hacia adelante, confirmado en dos chequeos). Antes solo se corregía al invitado: si una escena la hacía el compañero solo, la historia del host quedaba atrás y no se podía seguir. Se revisa a los 6 s de terminar una escena del invitado.
>   - El log de diagnóstico ya no se llena con la misma línea repetida.
> - **Pantalla negra tras una cinemática / Black screen after a cutscene (mod45):** si la pantalla sigue negra 5 s después de terminar una escena, se aclara sola (antes solo tras saltarla, cambiar de capítulo o de vista). Botón "Fix black screen" en el menú del mod (Insert). Los pasos de historia del compañero esperan si uno de ellos acaba de empezar una escena.
> - **Trabados sin poder avanzar / Stuck, nobody can go on (mod46, mod47):**
>   - Si el host reinicia y carga una partida desde el menú principal, el juego del invitado vuelve al menú y entra de nuevo en el mundo del host. Antes le mandaba su propia historia (trabada) y rompía también la partida recién cargada.
>   - Una escena del compañero que falta ver ya no espera a que se liberen los controles cuando es esa misma escena la que los bloquea; si quedó lejos, te lleva hasta ella.
>   - "Play a cutscene again" no deja lanzar dos escenas juntas (espera 10 s).
>   - El log de diagnóstico anota escenas y bloqueos de controles, y el de la partida anterior queda en `re9coop_debug.prev.log`.
>   - Controles bloqueados por la historia: a los 5 s se compara la historia con la del compañero y se toman los pasos que faltan (antes ese mismo bloqueo frenaba la corrección). Si se vuelven a trabar 3 veces en 5 min, un cartel dice cómo salir.
>   - Una escena que no termina en un juego y en el otro sí (45 s de más) se salta sola, si el juego permite saltarla.
>   - Puertas sin ID propio (`00000000`): compartían el mismo ID y una podía mover a otra. Ahora se reconocen por su posición (mod48).
>   - Al entrar, el invitado ya no recibe el capítulo completo dos veces seguidas.
>   - "Play a cutscene again" muestra solo las escenas de esta sesión (las de sesiones anteriores, con una casilla).
> - **Si falta algo, se sigue / Missing things no longer block (mod48):**
>   - Un mecanismo que no está cargado en un juego ya no frena la corrección de todos los demás.
>   - Si los controles se bloquean de nuevo tras liberarlos, el host toma los pasos de historia en los que el invitado va adelante.
>   - Si una escena trabada no se puede saltar, los pasos pendientes del compañero entran igual.
>   - Un arma del compañero cuyo modelo falta en tu juego se muestra con el modelo de una tuya.
>   - Autoguardado de seguridad del host cada 10 min sin guardar, en un momento tranquilo (ranura Auto, nunca una manual; opción en el menú).
> - **Informe de traba / Stuck report (mod49):** cuando los controles quedan tomados, el mod escribe en `reframework/data/re9coop_stuck.txt` qué los retiene; el log anota cada paso de historia y cada interacción. Es solo diagnóstico.
> - **Entrar más rápido / Faster join (mod50):** si falta un pedazo del mundo del host se pide solo ese, tras 1 s (antes se esperaban 30 a 60 s y se pedía todo de nuevo); el host responde aunque esté en una cinemática; el mundo se manda en menos de medio segundo a quien está en el menú; si el menú todavía no estaba listo, ya no se empieza de cero. El log del invitado dice cuánto tardó.
> - **Trabado entre dos cinemáticas / Frozen between two cutscenes (mod51):** cuando la historia pasa de una escena a la siguiente, la pantalla en negro y el jugador quieto son normales mientras carga. El mod ya no levanta el negro, no fuerza los controles, no te teletransporta ni mete pasos del compañero en ese rato (45 s como máximo; los pasos, 25 s), y esos botones del menú avisan que esperes. Si una escena pedida no arranca, queda anotado en `re9coop_stuck.txt`.
> - **Manda la historia del host / The host's story counts (mod52):** el host ya no toma solo la historia atrasada o adelantada del invitado, solo lo que el invitado hace en el momento (y el botón del menú, a mano). Cuando el host carga una partida (desde el menú o jugando), el invitado vuelve a entrar solo a ese mundo; mientras tanto no se acepta nada de su mundo viejo, y si ya entró al nuevo no se lo saca otra vez.
> - **Misión que no avanza / Mission not moving on (mod53):** cada paso de historia que hace el invitado se repite a los 4 y 15 s por si se perdió, y el host vuelve a tomar los que hizo el invitado en este mismo mundo y no llegaron (los del mundo viejo, no). El autoguardado de seguridad queda apagado: podía guardar a mitad de un paso de la misión.
> - **Pasos de historia de a uno / Story steps one at a time (mod54):** los pasos del compañero se aplicaban todos juntos y el juego solo hacía el último; lo que hacían los intermedios (puzzles, escenas, avanzar la misión) no pasaba. Ahora van en orden. Cada 5 s el host dice dónde está su historia y el invitado se pone al día. El mod recuerda cómo avanzó cada paso (`re9coop_story_paths.json`): si la misión queda quieta 20 s teniendo todo lo necesario, la hace seguir. Botón **Mission stuck: move it on one step**.
> - **Jefes invisibles / Invisible bosses (mod55):** `cp_B805` se trata como jefe: lo maneja un solo juego durante toda la pelea, no se esconde ni se guarda por un corte, y si el otro juego no lo tiene lo toma el host. Durante una cinemática el mod no mueve, esconde ni pasa enemigos.
> - **La misión iba y volvía / Mission going back and forth (mod55):** si tu juego hace tarde un paso que el compañero ya había hecho, la misión ya no retrocede.
> - **Pantalla negra antes del jefe / Black screen before the boss (mod55):** desde que la historia pide una escena, el mod suelta del todo a enemigos y NPC. Si a los 10 s no arrancó, suelta a quien tiene agarrado a tu jugador; a los 20 s devuelve pantalla y controles y te lleva con tu compañero.
> - **Enemigos que no se ven y pegan / Unseen enemies that hit (mod55):** una copia escondida queda dormida y no puede pegar ni agarrar.
> - **Entrar más fácil / Easier joining (mod56):** el invitado, parado en el menú principal, entra solo a la partida de un amigo con el que ya jugó (no si apretó Leave o si fue host la última vez). El host vuelve a abrir sesión al cargar partida si hosteó en las últimas 24 h. Si falla la conexión, reintenta 1 minuto. El amigo sale primero en el menú Co-op. Con tu propia partida cargada: mantener F9. Las dos cosas automáticas se apagan en el panel.
> - **Disparos del compañero / Partner's shots (mod57):** fogonazo en la boca del arma, sonido buscado por ID de arma (antes por modelo: un skin u otra arma quedaban mudos; si no llevás esa arma suena la tuya más parecida), una línea corta hasta donde pega la bala y el impacto dibujado por el juego, sin daño. Granadas y botellas no están incluidas.
> - **mod58:**
>   - **Sonido real del arma del compañero:** cada juego avisa qué armas lleva y el otro las precarga (invisibles y apagadas, solo su sonido). Un arma propia parecida solo se usa si esa arma no se puede cargar. Si el juego se cierra justo al cargar una, la próxima vez esa carga queda apagada.
>   - **Jefes que la historia guarda:** si la historia del host retira a un jefe que está cerca, se retira en los dos juegos. Antes el mod se lo pasaba al invitado y lo mantenía en pie.
>   - **Armas que faltaban:** un arma que la historia le da a uno le llega también al otro (mismo personaje) a los 15 s si no la tiene. Al entrar con el inventario guardado ya no se pierden las armas y llaves del mundo del host. Las levantadas del piso siguen siendo una por jugador.
>   - **Botón nuevo** en el menú del mod: "I'm missing weapons: give me the ones my partner has".
> - **mod59 (revisión a fondo de mod58):**
>   - **Jefes:** también cuenta como "la historia lo guarda" si primero lo manda lejos (más de 150 m de todos) o si desaparece por otra vía. Al invitado se le repite el aviso cada 4 s, y el tiempo de cinemática no cuenta.
>   - **Sonido de armas:** si cargar un arma cierra el juego, queda apagada solo esa. Si el arma no tiene ese sonido, suena una parecida en vez de nada.
>   - **Armas compradas** no se le regalan al compañero.
> - **Menú nuevo / New menu (mod60):** el co-op tiene su propia ventana al apretar Insert (se mueve y se agranda), con cuatro páginas: **Play** (compañero, teletransporte, invitar, dar objetos), **Fix** (cuando algo se traba, cada botón dice para qué es), **Options** y **More** (diagnóstico, qué se comparte, log). Se sacaron la autoprueba y los botones que no hacían nada. Si se cierra, se abre de nuevo desde "RE9 Co-op (online)" en el menú de REFramework.
> - **Más resistente / Hardening (mod61):**
>   - Un error en una parte (el cuerpo del compañero, un enemigo, un mensaje) ya no frena a las demás. Queda anotado una vez por minuto en `re9coop_debug.log` como `ERROR`.
>   - La cola de cambios durante una carga pasa de 1024 a 16384 y avisa si se llena.
>   - Botones rechazados con "the story is moving on": si pasaron 20 s, al apretar de nuevo funcionan.
>   - La revisión de sincronización se pide otra vez cada 12 s (hasta 3 veces) si el compañero no contesta.
> - **mod62:**
>   - **La historia retrocedía en medio del jefe / Story going back mid-boss:** si el compañero iba adelante, los pasos intermedios que tu juego hacía tarde (1000 -> 850) hacían retroceder la misión en los dos juegos. Ahora no vuelve atrás.
>   - **Jefe que desaparecía / Vanishing boss:** el mod tomaba cualquier guardado del jefe como "la historia lo retira" y se lo sacaba a los dos. Cerca tuyo ahora solo cuenta si hubo un paso de historia en los últimos 8 s; si no, un jefe que estaba por el compañero se mantiene.
>   - **Cambio de capítulo / Chapter change:** el invitado espera 20 s (antes 5) a que su juego pase solo de capítulo antes de saltar, y 60 s si llegó antes que el host (antes lo devolvía al capítulo viejo).
>   - **Inventario del personaje / Character's inventory:** al entrar a un capítulo nuevo con otro personaje ya no se le pone el inventario viejo guardado; queda el del mundo del host.
>   - **Diagnóstico:** el log anota armas y objetos clave al llegar a un capítulo y cada uno que aparece o desaparece, y cada pedido de aparición de un jefe.
> - **Linterna / Flashlight (mod63):**
>   - **Encandilaba / Blinding:** la linterna del compañero se dibuja sin destello de lente ni luz de relleno, a la mitad de brillo (ajustable en Options) y mucho más baja cuando te apunta.
>   - **No prendía / Wouldn't turn on:** si tu compañero, con el mismo personaje y a tu lado, puede usar la suya y vos no, a los 6 s se destraba la tuya (también al host). Botón "My flashlight doesn't turn on" en la página Fix.
> - **Cosas que da la historia / What the story gives (mod64):**
>   - Un arma u objeto clave que la historia le dio a tu compañero mientras vos cargabas el capítulo, o sin lugar en el bolso, se perdía. Ahora espera (10 min) y entra cuando se puede.
>   - Tras cargar una partida, el mod creía que ya te lo había dado y no lo repetía. Corregido.
>   - Armas que se pierden al cambiar de capítulo: a los 30 s vuelven solas si el mismo personaje de tu compañero las conserva.
>   - El botón de armas ahora trae también linterna y tamaño del bolso.
>   - El log anota las acciones de la historia que dan o sacan objetos y luz.
> - **mod65:** corregido un error de mod63 que impedía cargar el script al abrir el juego (`attempt to index a nil value (global 'ext')`).
> - **mod66:**
>   - **Leon gimiendo sin parar / Endless moaning:** los sonidos del cuerpo del compañero vuelven a ir pegados a su copia, así el "parar" del juego los alcanza. También se envían los cortes de sonido, y se callan todos al esconderla, alejarse o destruirla.
>   - **Puzzles y puertas se arreglan solos / Puzzles and doors fix themselves:** lo que está hecho en un juego y en el otro no, se completa en el otro, sea host o invitado (unos 8 a 30 s después de hacerlo, y cada 90 s). Antes el host le mandaba su estado viejo al invitado y le deshacía lo hecho.
>   - Un cambio de un puzzle que todavía no está cargado en tu juego (estás lejos) ya no se pierde: se aplica al llegar. Y al cargarse, su estado inicial ya no pisa lo que hizo el compañero.
>   - "Lock again" y "Open" ahora valen en los dos juegos (antes solo en el tuyo).
> - **mod67: nadie sale al menú para sincronizar / Nobody is sent to the menu to sync:** si el host muere o carga una partida, el invitado se queda jugando y los dos mundos se juntan, siempre hacia adelante (historia, puzzles, puertas, baúl). Reemplaza lo de mod46 y mod52. Volver a entrar por el mundo del host es opcional: mantener F9. Para volver de verdad a un guardado viejo, el invitado sale primero al menú; si se queda, su avance pasa al host.
> - **mod68: ascensores juntos / Elevators together:** si uno baja o sube y el otro está a menos de 30 m, el mod lo sube a su cabina; si no se pudo, al llegar lo deja al lado (opción "Ride elevators together").
>   - **Cambio de zona / Changing area:** un ascensor, una puerta o una escena puede pasar a otra zona sin pantalla de carga (`Chap4_1020` -> `Chap4_20`). Con uno de cada lado no se veían, se descartaba lo que hacía cada uno y a los 20 s el invitado saltaba con una pantalla de carga. Ahora las zonas del mismo mundo cargado cuentan como una sola.
>   - **Ir al capítulo del compañero:** va a la escena donde está, no se pisan dos saltos, y al llegar te deja al lado (antes, al principio del capítulo).
>   - El log anota el estado de cada ascensor cercano.
> - **mod69: armas que no salían al scrollear / Weapons missing from the wheel:** un arma que el mod ponía en la mochila quedaba sin lugar en el selector. Ahora recibe sola un lugar libre (una vez: si la sacás vos, queda afuera). Botón en **Fix**: "A weapon I carry isn't in the weapon wheel".
> - **mod70/71: puertas que quedaban a medias / Doors left half open:** el mod avisa cuando algo se usó, movió la historia y no terminó (ascensor `Gm21_003`, `Chap4_1020`), y anota sus piezas en el log. No lo termina solo: marcada como hecha, esa puerta siguió cerrada. Sin resolver todavía; mientras tanto, cargar el guardado anterior. "Look around me" (en **Fix**) también anota las piezas.
> - **mod72/73: la puerta que se cerraba sola / The door that shut again:** si el compañero ya la tenía hecha en su mundo, su juego mandaba el paso siguiente y cerraba la que el host recién abría. Ahora ese paso espera mientras alguno esté a menos de 8 m (10 minutos como máximo) o hasta que el juego del host termine. Probado en simulación.
> - **Versión:** `0.17.2-mod73`. Si tu compañero tiene otro archivo, el log muestra `WARNING: ... runs co-op ...`.
>
> Ambos jugadores deben usar este mismo archivo. / Both players must use this same file.

Online co-op mod (up to **4 players**) for **Resident Evil Requiem** (Steam) using Steam lobbies and Steam's peer-to-peer relay (`ISteamNetworkingMessages`). No port forwarding or VPN required.
Also playable **without Steam's lobbies** over a LAN or a virtual LAN such as **Radmin VPN** (direct connection by IP).

> **Community & Support (EN / RU):** Join the [**RE9 Co-op (Online) Discord**](https://discord.gg/pg3xxpKk9q) to find co-op partners, get setup help, and follow updates.
> **Nexus Mods:** https://www.nexusmods.com/residentevilrequiem/mods/3351

Inspired by *RE2 Co-op: HUNK* (Nexus Mods #2938); written completely from scratch for Resident Evil Requiem.

---

## Requirements

- **Resident Evil Requiem** (Steam version, PC)
- **Steam** running with Steam Overlay enabled (for Steam invites); not needed for a direct connection (LAN / Radmin VPN)
- Both players must use the **exact same mod version** (`v0.17.2`)
- Everything else needed (`dinput8.dll` REFramework nightly `01432`, Lua mod script, and `re9coop_net.dll`) is included in the release ZIP.

---

## Installation (All Players)

1. Download **`RE9_Coop_Online_v0.17.2.zip`** from the [GitHub Releases page](https://github.com/haisuts/re9-coop-online/releases/latest).
2. Open your **Resident Evil Requiem** installation folder (the folder containing `re9.exe`, typically `...\steamapps\common\RESIDENT EVIL requiem BIOHAZARD requiem`).
3. Extract the ZIP directly into that folder and allow folders/files to merge:
   - `dinput8.dll` — REFramework nightly build `01432` (commit `d052e8f`), unmodified. Replaces an older `dinput8.dll` if you already have REFramework installed.
   - `reframework/autorun/re9coop_main.lua` — Main co-op mod script.
   - `reframework/plugins/re9coop_net.dll` — Native Steam lobby & P2P networking plugin (uses the game's own `steam_api64.dll`; no extra runtimes needed).
   - `licenses/` — REFramework license and third-party notices.
4. Launch **Resident Evil Requiem** through Steam.

---

## How to Play Together

Select **`Co-op`** directly from RE9's **Main Menu** (added as a separate entry right above `Exit`, keeping `Store` intact) to open the native in-game **Co-op Lobby**, where you and your partner stand side by side in the 3D scene and can choose your **Character** (`Story Default` / `Grace` / `Leon`), **Control Mode** (`Story Default` / `Third Person` / `First Person`), and **Scene** before starting.

*(For advanced settings or diagnostics, press **`Insert`** → **`Script Generated UI`** → **`RE9 Co-op (online)`**.)*

### Host (Your World & Story Are Shared)
1. Click **`Co-op`** on the Main Menu and select **`Start a Session`** (or load your save / start a **New Game** first and host from the `Insert` menu).
2. *(Optional)* Toggle **`Lobby Privacy`** to **`Public ID`** if your friend is not on your Steam friends list.
3. Invite your friend in one of two ways:
   - Select **`Invite Steam Friends`** and invite them via Steam, **or**
   - Select **`Copy Lobby ID`** and send the Lobby ID to your friend.
4. Once your friend is in the lobby, select **`Continue Last Save`**, **`Load Save...`**, or **`New Game`** right inside the native Co-op Lobby.

### Guest (Joining the Host's World)
1. Stay on the **Main Menu** (or open **`Co-op`** on the Main Menu) — do **not** load your own single-player save first. The mod automatically loads the host's world snapshot into your game without touching your personal save slots. *(If you accidentally joined while on a loaded save, click **`Return to Main Menu & Join Host Fresh`** inside the `RE9 Co-op (online)` menu and the mod will return you to the title screen and join automatically.)*
2. Join using any method:
   - Accept the Steam invite (`Shift+Tab`) — the mod joins automatically, **or**
   - In the native Co-op Lobby, select your friend's name under **`Friends`**, **or**
   - Copy the host's Lobby ID and select **`Join by Clipboard ID`**.
3. Once the host launches a save or New Game, your game receives the host's compressed world snapshot over Steam P2P and spawns you next to the host.
4. If you spawn far apart, use **`Teleport to partner`** in the `Insert` menu.

### Without Steam: Direct Connection (LAN / Radmin VPN)

Play over a LAN, a virtual LAN (**Radmin VPN**, Hamachi, ZeroTier, Tailscale) or a forwarded UDP port; no Steam lobby or Steam relay needed.

1. Everyone joins the same network (e.g. one **Radmin VPN** network: its addresses start with `26.`).
2. **Host:** Main Menu → **`Co-op`** → **`Start a Direct Session (LAN / Radmin VPN)`** → **`Copy Your Address`** (e.g. `26.12.34.56:27450`) and send it to your friends. Then **`Continue Last Save`**, **`Load Save...`** or **`New Game`** as usual.
3. **Guests:** copy the host's address, then Main Menu → **`Co-op`** → **`Join by Clipboard (Lobby ID or IP)`**.
   - Or in the `Insert` menu: **`Host's address`** → **`Join by address`**.
4. Windows may ask to let the game through the firewall the first time the host starts: **allow it** (private networks). If guests get *no answer from the host*, allow `re9.exe` for **UDP port 27450** in Windows Defender Firewall (the port can be changed in the `Insert` menu).

Up to 4 players. All traffic goes through the host's PC, so only the host needs to be reachable. Every player still needs the same mod version.

### Continuing a Co-op Run on Another Day
1. **Host:** Launch the game, click **Continue** to load your save, and click **`Host a co-op session`**.
2. **Guest:** Launch the game, stay at the **Main Menu**, and join the host's lobby.
3. The guest automatically receives the host's world again, and the mod restores the guest's own carried inventory/gear saved for that host (`reframework/data/re9coop_coop_<HostSteamID>.json`).

---

## Features

- **Main Menu Co-op Lobby & 3D Diorama**: Open **`Co-op`** directly from RE9's Main Menu with Grace & Leon standing side by side, synced **Character** and **Control mode** selectors, Steam friend list / invites / Lobby ID, and direct `Continue Last Save` / `Load Save...` / `New Game` launch controls.
- **Character selection (P1 & P2 independently)**: Play as **Leon** or **Grace** in any chapter (`Story default` / `Leon` / `Grace` in the Title Co-op Lobby or `RE9 Co-op (online)` menu) so you can run Leon + Grace together (`Story default` must be restored to save to story slots).
- **Control mode selection (`Story default` / `Third Person` / `First Person`)**: Choose your preferred camera perspective independently per player.
- **Top-Right Partner HUD & full-body puppet**: Top-right partner HP/status card, costumes/hair, 68/84-joint animated poses (`30 Hz` default), properly hand-aligned equipped weapon, muzzle flash, flashlight, footsteps, breathing, gun sounds, name tag with ping and HP%.
- **Shared enemies & bosses**: Each enemy is simulated by the nearest player (with 3 m hysteresis); the partner sees a pose-synced puppet whose hits register on the owner. Bosses (`cp_B700`, `C100`, `C510`, `C900`, `D100`, `D110`, `B052`, `C610`) stay with one runner unless they go down/leave. Killed enemies (including already-despawned enemies when reconnecting) sync across both games.
- **Shared world & progress**:
  - Doors (`GmDoorV3`), drawers, levers, switches, breakables, and puzzle locks/counters (including coin lockers / parlor cabinets `Gm02_032`, sun/moon/star emblems, safes, and pencil rubbing).
  - Story steps (`LevelFlowManager`), chapter transitions, and synchronized/skippable cutscenes.
  - Crafting recipes unlocked by one player unlock for both.
  - Shared item box (`ItemBox` / `ShareItemBox`) with live add/remove sync and merge on join.
  - Weapons, key items, maps, and upgrades are per-player; ammo, healing, materials, and enemy drops are shared (or per-player via the menu toggle).
  - **`"Give to partner"` (In-Game Inventory Menu)**: Select any healing item, ammo, crafting material, or subweapon in your in-game Inventory and choose **`Give to partner`** directly from the item context menu to drop it for both players.
- **Co-op survival & reconnect**:
  - **Native Revive Prompt (`"Give a hand"`)**: Fatal hits put you into a downed state while your partner is alive nearby; walking up to a downed partner displays the native in-world **`Give a hand`** prompt — hold **Interact (`F` / `E` / gamepad)** for 2.5 s to revive them (or auto-revive at partner after 30 s).
  - **Grab rescue**: Shooting or meleeing an enemy grabbing your partner frees them immediately.
  - **Auto-reconnect & out-of-bounds rescue**: Automatically rejoins after drops/crashes and pulls players back if they fall below the map.
- **Sync Check diagnostic**: Automatic and manual (`Check sync with partner`) comparison of story flows, gimmicks, items, enemies, and player puppets, written to `reframework/data/re9coop_sync_report.txt`.

---

## Troubleshooting

- **`not a RE9 co-op lobby` / `host runs another mod version`**: Both players must be on the exact same mod version (`v0.17.2`).
- **Friend doesn't see the session**: Enable **`Anyone with the ID can join`** on the host and connect via **`Copy lobby ID`** → **`Join by ID`**.
- **Steam invites don't open / fail**: Make sure the Steam Overlay is enabled in Steam settings for Resident Evil Requiem.
- **Port forwarding**: Not required; traffic goes over Steam's `ISteamNetworkingMessages` relay / direct P2P.
- **Direct connection: "no answer from 26.x.x.x:27450"**: Check both PCs are in the same Radmin VPN / LAN network, the host has started the direct session, and Windows Firewall allows `re9.exe` (UDP 27450) on the host.
- **`[Missing file] Character/ch/ch02/...pfb` messages on screen**: Fixed in v0.17.0 (the mod no longer probes prefab names that don't exist). They were harmless and not caused by the game's region.
- **Doors stuck closed in an existing save (`Chap3_10` / double doors, the nurse stops at a door)**: Since v0.17.0 the mod frees them by itself a few seconds after loading. If one is still shut, open **`Insert`** → **`RE9 Co-op (online)`** and click **`Free stuck doors`**, then save at the next checkpoint/typewriter.
- **Can't move, but the menu and inventory open**: wait 30 s (the mod lets go of the lock by itself) or press `Insert` and click **`Unstick my controls`** on the co-op window's **`Fix`** page.
- **Script crash when clicking "Reset scripts"**: Do not use REFramework's *Reset scripts* button while co-op is active; restart the game instead.
- **Logs & diagnostics**: Check `re2_framework_log.txt` in the game folder and `reframework/data/re9coop_sync_report.txt` from both players when debugging issues.

---

## Uninstall

Delete the following files from your Resident Evil Requiem folder:
- `reframework/autorun/re9coop_main.lua`
- `reframework/plugins/re9coop_net.dll`
- `reframework/data/re9coop_config.json` (and optional `re9coop_coop_*.json` / `re9coop_sync_report.txt`)
- Delete `dinput8.dll` only if you do not use any other REFramework mods.

---

## Known Limitations

- Both players must be in the same chapter; the partner puppet is hidden across area/chapter boundaries until both load into the same area.
- Sound effects for a weapon the listener does not hold may not play if its sound bank is not loaded in memory.
- Hanging lamps in `Chap3_01` can desync visually between clients; their shared light switch stays synced.

---

## Changelog Highlights

- **v0.17.2 (`PROTO 22`, `net 0.4.0`)**: **Story key items now go to every player in the chapter**, no matter who played the scene or made the discovery (fixed on a 3-player stand: in the prologue hotel, when one guest found Grace's photo `it60_00_083` or the key `it60_00_089`, the other players now receive them too — once each, with no duplicates); re-verified the prologue bed photos flashback across 3 players (`flow 1200`).
- **v0.17.1 (`PROTO 22`, `net 0.4.0`)**: With three players, cutscenes no longer replay for everyone: a scene already seen together isn't played again from a partner, and the game's own repeat is skipped. An item a lock showed while your partner used it (the wire cutters on the hotel door) no longer stays hanging in the air. A guest no longer gets a second copy of a key item (Grace's photo) each time they rejoin and the story hands it out again. The prologue's photos on the bed start the flashback again when the guest made the discoveries (the two games' story steps crossed and undid each other), and the NPC in the flashback stands where the host's does on the guest's screen. **NPC companions now follow whichever player is nearest** (they used to wait for the host only), and **every enemy has one health for all players** (your hits and your partner's take from the same bar).
- **v0.17.0 (`PROTO 21`, `net 0.4.0`)**: **NPC companions are shared** (the host's game runs them, e.g. the Chap3_10 nurse; guests see the host's, walking through the same doors); **Direct connection without Steam** (LAN / Radmin VPN / Hamachi / ZeroTier / forwarded UDP port, up to 4 players, reliable in-order delivery with resends, host relays between guests); fixed a guest crash minutes after loading the host's world (strings written into the game's restored objects were freed by Lua: `String.Equals` in `LockOnTargetDriver`); removed the on-screen `[Missing file] ...ch0200_XX_YYY.pfb` warnings (part prefab probing); fixed the `clearOccupyTarget` `NullReferenceException` in the stuck-input recovery. Leon's weapons that showed in the inventory but couldn't be equipped are made again; the sync check now repairs what differs (the host sends the guest the story steps and gimmick states it missed); input locks are watched the whole session (and **Unstick my controls** in the menu); the partner's kills wait until a cutscene here is over (a host crash after a skip); doors a scene held in old saves (Chap3_10 nurse) are freed by themselves on every load. The partner's weapon on their character shows on the right joint again (it went to the hand with the hip's offset: invisible or at an odd angle). Its slide, trigger and magazine now move when the partner shoots and reloads. The copy's weapon no longer goes missing or sinks into the palm. A guest that couldn't load the host's world (the menu ignored Continue) no longer gets stuck without a weapon: Continue is retried, and a stuck guest joins again once.
- **v0.16.1 (`PROTO 20`)**: Fixed guests on `fresh_join` / New Game spawning into a previous chapter (`Chap3_10`/`Chap3_01`) or retaining stale `me.chapter` across `requestReset`/`onNewGame`, prevented premature `skip_cutscene` + `story.follow` chapter jumps mid-setup, added stuck fade & input/occupy lock recovery (`fade_watch` + `unlock_stuck_player`), prevented stale later-chapter co-op inventory snapshots (`re9coop_coop_<host>.json`, e.g. Hotel `Chap3_01`) from restoring into New Game / earlier chapters (`load_kit` chapter guard), and added automatic `PLAY_KIT` fallback for guests entering Leon's chapters (`User01`) with an empty inventory.
- **v0.16.0 (`PROTO 20`)**: Expanded online co-op & Main Menu 3D Lobby to **up to 4 players** (`MAX_PLAYERS = 4`, multi-peer enemy ownership arbitration, per-peer initial sync, and multi-partner `"Give a hand"` revive); fixed `TitleDioramaControllerV2` DepthOfField/MotionBlur lobby blurring and `UI1010` button lock after clicks; fixed Grace lobby T-pose (`IDLE_PRESETS.cp_A100`); fixed `Chap3_10` Leon Chainsaw (`Gm99_086`) vanishing on grenade/pickup; fixed Marie (`cp_C100`) & Stalker (`cp_B800`) puppet animations and pop-ins; fixed door angle streaming, `GmDoubleDoorV3` sync, **`Free stuck doors`** for double/event doors (`Gm08_022`/`Gm08_023`), and NPC auto-opening of unlocked doors (`ext.npc_doors_late`); fixed `Chap3_01` Grace->Leon inventory wipe & `InvalidOperationException` guards.
- **v0.15.0 (`PROTO 19`)**: Native **`Co-op`** entry directly inside RE9's Main Menu (`UI1010` + dedicated 3D studio stage, preserving `Store`), **`Give to partner`** inside the in-game Inventory context menu (`UI2200`), and native 3D world **`Give a hand`** revive prompt (`UI2010` + hold Interact).
- **v0.14.0 (`PROTO 18`)**: Added **Main Menu Co-op Lobby & 3D Diorama** (with synced **Character** & **Control mode** selectors, Steam invites, and `MSG.LOBBY`), **`Control mode`** (`Story default` / `Third Person` / `First Person`), and the **Top-Right In-Game Partner HUD** (`30 Hz` smoothing).
- **v0.13.0 (`PROTO 17`)**: Added **Character selection** (`Story default` / `Leon` / `Grace`) so Host and Guest can each pick Leon or Grace in any chapter while keeping inventory, weapons, and flashlight synced (with story-slot save protection while using a non-story character); fixed **`fresh_join` joining on a loaded save** (`has_own_save()` ignores `System` settings slots, waits for `TitleFlowController` menu-ready phase `7`, adds 1-click **`Return to Main Menu & Join Host Fresh`**, warns and pauses world/teleport actions if already on a loaded save, and fixes guest cold-boot `auto_rejoin`); fixed weapon hand alignment (`read_weapon()` picks drawn hand weapons and syncs `ParentJoint`, `LocalPosition`, and `LocalRotation`).
- **v0.12.9**: Fixed shared pickups reappearing after reconnect (`ext.send_pickups` now includes already-taken shared items in `world.items` + `world.pending_taken` queue), fixed dead/despawned zombies staying alive or lying frozen on reconnect (`MSG.ENEMIES_DEAD` + `foes.kill_step`), improved shared item box change detection (`app.Inventory` hooks + `_GuiItemBoxHandle` + 10 s window), and fixed parlor coin counter `Gm02_032` (`_LeftUsageCount`) live sync in `gim.catch_up`.
- **v0.12.8 (`net 0.3.3`)**: Added MSZIP world-snapshot compression (`~765 KB -> ~131 KB`), Steam relay status & direct/relay P2P diagnostics, pinned host lobby key, and auto-reset of broken P2P sessions.

---

## Credits & AI Disclosure

- **Author & Contributors:** [@haisuts](https://github.com/haisuts) ([Contributors](https://github.com/haisuts/re9-coop-online/graphs/contributors))
- **REFramework** by praydog and contributors (MIT License), bundled unmodified as `dinput8.dll` with notices in `licenses/`.
- Inspired by *RE2 Co-op: HUNK* (Nexus Mods #2938); no code reused.
- RE9 file path lists reference Ekey's `REE.PAK.Tool` project.
- Built and verified using the [coop-anything](https://github.com/cranebeaker/coop-anything) and `universal-modder` plugins with AI coding agents (Claude by Anthropic and Gemini / Antigravity).

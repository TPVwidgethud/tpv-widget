TPV Widget 2.7.43 - overlay for TrainingPeaks Virtual
===================================================
English | Svenska | Français

ENGLISH
-------
An always-on-top widget shown over the TrainingPeaks Virtual (TPV) window: W'bal gauge, power,
draft and braking, corner advice, profile of the road ahead, next climb with its own profile coloured by slope, graphs.
It never touches the game: it only reads the data TPV publishes.

Nothing to install
1. Recommended: before unzipping, right-click the .zip file > Properties > tick "Unblock" > OK.
   Otherwise Windows may ask for confirmation on the first start.
2. Unzip the TPVWidget folder anywhere (for example in Documents).
3. Double-click "Start TPV Widget.cmd". A black window opens for a second, then the widget appears.
   For a shortcut: right-click "Start TPV Widget.cmd" > Send to > Desktop.
Settings, learned corners and learned route profiles stay in this folder.
Update: offered at start. When a newer version is published on GitHub (github.com/TPVwidgethud/tpv-widget),
"Start TPV Widget.cmd" shows what is new and asks: Install keeps your settings, Not now starts
the version you have. To never be asked: create an empty file named no-update.txt in this folder.
Remove: close the widget (☰ > Close widget) and delete the folder.

Use
- Start the widget preferably before TPV.
- ☰ button at the top right of the widget: tabs DISPLAY (profiles and displayed items), LAYOUT,
  RIDER (FTP, W', CP: click a value to type it) and OTHER. A profile (Race, Climb, Training, Stream,
  Minimal) keeps its own displayed items, layout and position; changes are saved in the selected one.
- Moving: drag ☰ to move part 1, and the ✥ grip that appears above the corner of part 2 or 3 when the mouse is over it, no
  menu needed. ☰ > LAYOUT > Lock positions hides the grips so nothing moves by accident.
- Game HUD (new, off until you turn it on): the HUD tab of the menu (or DISPLAY > GAME HUD) lays a HUD over the
  game window, or double-click "Start TPV HUD.cmd" to get only the HUD, without the widget windows (a TPV HUD icon
  near the clock opens its settings; Ctrl+Alt+F11 opens the menu over the game). It shows while you ride and the
  game is the front window of its screen, follows the window's size, and folds away while you use the game's menus.
  Top banner, from the game's left edge to its minimap: event line (name, position, lap, groups, distance, climbing,
  WATCHING, countdown to your next event), 30-day best efforts, W'bal gauge, 8 stats, power / heart rate / cadence,
  virtual gear and tactical position LEFT / RIGHT (read from the game's own indicator, so the bike's buttons work
  too), a strip of values you choose, and W'bal, draft and brake bars. Also: coach messages, the W'bal phrase, the
  groups around you with their gap trend (events only), a wind dial over the game's own, and the next climb from
  1 km before its foot (length, average slope, coloured profile, time to the top at your current power); with best
  efforts shown, the climb goes under them and they keep only the 2 closest to a record.
  The arrow next to the banner's menu button folds the HUD into a small pill (SHOW brings it back).
  "EDIT THE HUD ON THE GAME" (HUD tab): drag a part to move it, its yellow edges = width / height, right-click = hide
  or show it, double-click = as it was, DONE ends. Sizes, parts and values are chosen in the HUD tab.
  The game's own map and nearest riders list stay visible. Only the + and - keys are watched (virtual gear) while
  the game is in front; nothing else you type is kept.
- Ride highlights: when the game saves the ride file at the end of a session, the widget shows a summary
  card of the ride: duration, distance, elevation, power (average, normalized, intensity, TSS), heart rate,
  a power graph coloured by zone, time in zones, best efforts (gold when a 30-day best was beaten) and a few
  highlights (lowest W'bal, longest effort above CP, time at the front, braking score). The picture is saved
  in Documents\TPVirtual\Highlights to share it, and shown on the phone screen too. "Last ride highlights"
  in the OTHER tab shows it again; switch the automatic card off with "Ride highlights at the end".
- 30-day bests: your best power over 5 s, 30 s, 1 min, 5 min and 20 min in the last 30 days, read from the
  ride files the game saves on this PC (nothing is sent anywhere). The "30-day bests" block shows them with
  one gauge per duration: filled to the best of the current ride (watts and % of the 30-day best, gold at a new best),
  a white mark where you are now, and the 30-day best with its date on the right. Beat one during a ride and a "NEW 30-DAY BEST" message with confetti
  appears over the game (and on the phone), with the new value. Switch it off with "Record confetti".
  Nothing is celebrated on your very first ride, when there is no history yet.
- Phone screen: ☰ > OTHER > Show on my phone shows a QR code. Scan it with a phone or tablet on the same
  Wi-Fi as the PC: four screens appear on it, live: W'BAL (W'bal and power), GAPS (riders and groups
  ahead and behind), ROUTE (distance, road profile, next climb) and COACH (next bend, missed bends).
  Swipe left or right, or tap a name at the bottom, to move between them. Add the page to the home
  screen to use it like an app.
  Customize with the pencil at the top: every block of the PC widget can go on the phone (+ Add a
  block), x removes one, - / + change its size, the arrows move it; screens can be renamed, moved,
  hidden, deleted or added (+ SCREEN). Done saves; Reset goes back to the four starting screens. Each
  phone keeps its own screens. The music buttons on the phone control the PC's music.
  The first time, Windows may ask about the firewall: allow private networks. Nothing goes to the
  internet; the values only travel on your home network. Tap the phone screen once after opening the page:
  it then stays on (a yellow hint asks for it).
- Adding: a green + appears above the corner of each part when the mouse is over it: it lists the
  items not shown yet, click one to add it to that part.
- Edit layout: drag blocks, drag the ◢ corner of the block under the mouse, or its - / + badge = size of that block only
  (50 to 300 %, click the % = back to 100 %), x = remove it, double-click = full row, right-click a gauge or graph = two on one line,
  braking banner = drag to place it, - / + buttons on it = size, edges = resize. Esc when done.
- Shortcuts: Ctrl+Alt+F8 layout | Ctrl+Alt+F9 show/hide | Ctrl+Alt+F10 quit.
- WIND gauge: you seen from above, heading up; the arrows blow from where the wind comes from.
  Red = against you, yellow = from the side, green = pushing you. Next to it: HEADWIND,
  CROSSWIND FROM THE LEFT..., the speed, and the head/tail and side parts in km/h.
- TACTICS (race):
  ATTACK = a rider near you clearly faster than the riders around him,
  shown in its own block only. GROUP AHEAD / GROUP BEHIND = gap, size, and whether it is closing
  (green) or opening (orange), with the time to catch them. AT THE FRONT = time pulling with
  no draft in a group (orange after 30 s, ROTATE! after 1 min) and the share of the ride in
  the wheels. TEAM = your teammates' gaps (from the team code in TPV).
- MUSIC block: title of the song playing and previous / play-pause / next buttons, for the music
  Windows controls (YouTube or YouTube Music in a browser, Spotify...). The buttons can be clicked
  during a ride without leaving the game. Also Ctrl+Alt+F1 previous | Ctrl+Alt+F2 play/pause |
  Ctrl+Alt+F3 next. "Song title" in the displayed items hides the title, for example on a stream.

Read automatically
- Your name, FTP, CP and W': from the TPV logs (Documents\TPVirtual\LogFiles).
  W'bal is only computed for your own rider.
  W'bal gauge: above CP the big number is the time left before empty (at your 5 s power), below CP
  it is the level with the time to refill. Green, yellow (under 50 %), orange (under 25 %), red and
  flashing (under 10 %). MAX 1 MIN / MAX 5 MIN: the power you can still hold that long. White arrow:
  where the current effort started; red mark: lowest of the ride; hatched end: lost to fatigue.
  "W'bal details" in the displayed items adds the lowest level and the largest drop.
  ☰ > FTP, W' (kJ) and CP (W'BAL): - / + forces your own value (shown in orange with SET), AUTO goes back
  to the TPV value.
- Fatigue on long rides: after the first 1000 kJ, CP and W' fall a little for every 1000 kJ of the
  ride, and W' refills more slowly after each effort that took half of it. Late in a race W'bal no
  longer climbs back to 100 %, and the top line shows "CP -x % (fatigue)".
  ☰ > RIDER > FATIGUE: AUTO learns your own rate from your rides (your best 1 and 5 min efforts,
  fresh against after many kJ); it starts at 3 % per 1000 kJ. - / + or typing forces a value.
  "Reset learning" (click twice) forgets what was learned. Kept only on your PC (durability.json).
- Ride data: Documents\TPVirtual\Broadcast.
- Route profiles: route files installed by TPV, matched from the GPS position.
  Event route: when the game has not installed it, the widget reads it when the event opens, from
  the public event page on tpvirtualhub.com (only the event and route names are used). It is not
  kept: it is deleted when the event ends.
  On other roads the widget learns the profile as you ride.

If the widget stays on "Waiting for game data" during a ride: check that the folder
Documents\TPVirtual\Broadcast holds a focus.json file that keeps updating.

SVENSKA
-------
En widget som alltid ligger överst, ovanpå fönstret för TrainingPeaks Virtual (TPV): W'bal-mätare,
effekt, draft och inbromsning, kurvråd, profil för vägen framåt, nästa backe med sin egen profil färgad efter lutning, grafer.
Den rör aldrig spelet: den läser bara de data som TPV publicerar.

Inget att installera
1. Rekommenderas: högerklicka på .zip-filen innan du packar upp den > Egenskaper > kryssa i
   "Avblockera" > OK. Annars kan Windows be om en bekräftelse vid första starten.
2. Packa upp mappen TPVWidget var du vill (till exempel i Dokument).
3. Dubbelklicka på "Start TPV Widget.cmd". Ett svart fönster öppnas en sekund, sedan visas widgeten.
   För en genväg: högerklicka på "Start TPV Widget.cmd" > Skicka till > Skrivbord.
Inställningar, inlärda kurvor och inlärda vägprofiler sparas i den här mappen.
Uppdatering: erbjuds vid start. När en nyare version finns på GitHub (github.com/TPVwidgethud/tpv-widget)
visar "Start TPV Widget.cmd" vad som är nytt och frågar: Install behåller dina inställningar,
Not now startar den version du har. För att aldrig bli tillfrågad: skapa en tom fil som heter no-update.txt här.
Borttagning: stäng widgeten (☰ > Close widget) och radera mappen.

Användning
- Starta helst widgeten före TPV.
- Knappen ☰ uppe till höger på widgeten: flikarna DISPLAY (profiler och visade delar), LAYOUT,
  RIDER (FTP, W', CP: klicka på ett värde för att skriva det) och OTHER. En profil (Race, Climb, Training,
  Stream, Minimal) har egna visade delar, layout och position; ändringar sparas i den valda profilen.
- Flytta: dra ☰ för att flytta del 1, och greppet ✥ som visas ovanför hörnet på del 2 eller 3 när musen är över den, för att flytta
  den delen, utan meny. ☰ > LAYOUT > Lock positions döljer greppen så att inget flyttas av misstag.
- Spelets HUD (nytt, av tills du slår på den): menyns flik HUD (eller DISPLAY > GAME HUD) lägger en HUD över
  spelfönstret, eller dubbelklicka på "Start TPV HUD.cmd" för att bara få HUD:en, utan widgetfönstren (en TPV
  HUD-ikon vid klockan öppnar inställningarna; Ctrl+Alt+F11 öppnar menyn över spelet). Den syns medan du cyklar och
  spelet är det främsta fönstret på sin skärm, följer fönstrets storlek och viks undan när du använder spelets menyer.
  Banderoll upptill, från spelets vänsterkant till minikartan: eventrad (namn, placering, varv, grupper, distans,
  höjdmeter, WATCHING, nedräkning till ditt nästa event), bästa insatser 30 dagar, W'bal-mätare, 8 värden, effekt /
  puls / kadens, virtuell växel och taktiskt läge LEFT / RIGHT (läst från spelets egen indikator, så cykelns knappar
  fungerar också), en remsa med värden du väljer, och staplar för W'bal, drafting och broms. Dessutom: coachens
  meddelanden, W'bal-frasen, grupperna runt dig med lucktrend (bara i event), en vindmätare över spelets egen, och
  nästa backe från 1 km före foten (längd, snittlutning, färgad profil, tid till toppen med din nuvarande effekt);
  när bästa insatser visas hamnar backen under dem och de behåller bara de 2 som är närmast ett rekord.
  Pilen bredvid banderollens menyknapp viker ihop HUD:en till en liten etikett (SHOW tar tillbaka den).
  "EDIT THE HUD ON THE GAME" (fliken HUD): dra en del för att flytta den, gula kanter = bredd / höjd, högerklick =
  dölj eller visa, dubbelklick = som förut, DONE avslutar. Storlekar, delar och värden väljs i fliken HUD.
  Spelets egen karta och lista över närmaste åkare syns kvar. Bara tangenterna + och - bevakas (virtuell växel)
  medan spelet är i förgrunden; inget annat du skriver sparas.
- Turens höjdpunkter: när spelet sparar turfilen i slutet av en session visar widgeten ett sammanfattningskort:
  tid, distans, höjdmeter, effekt (snitt, normaliserad, intensitet, TSS), puls, en effektgraf färgad efter
  zon, tid i zoner, bästa insatser (guld när ett 30-dagarsrekord slogs) och några höjdpunkter (lägsta W'bal,
  längsta insats över CP, tid i täten, bromspoäng). Bilden sparas i Documents\TPVirtual\Highlights så att du
  kan dela den, och visas även på telefonskärmen. "Last ride highlights" under fliken OTHER visar den igen;
  stäng av det automatiska kortet med "Ride highlights at the end".
- 30-dagarsrekord: din bästa effekt över 5 s, 30 s, 1 min, 5 min och 20 min de senaste 30 dagarna, läst från
  turfilerna som spelet sparar på datorn (inget skickas någonstans). Blocket "30-day bests" visar dem med
  en mätare per tid: fylld till turens bästa (watt och % av 30-dagarsrekordet, guld vid nytt rekord),
  ett vitt streck där du ligger nu, och rekordet med datum till höger. Slår du ett under en tur visas "NEW 30-DAY BEST" med konfetti över spelet
  (och på telefonen), med det nya värdet. Stäng av det med "Record confetti". Inget firas på din allra
  första tur, när det inte finns någon historik än.
- Telefonskärm: ☰ > OTHER > Show on my phone visar en QR-kod. Skanna den med en telefon eller surfplatta på
  samma wifi som datorn: fyra skärmar visas där i realtid: W'BAL (W'bal och effekt), GAPS (åkare och
  grupper framför och bakom), ROUTE (distans, vägprofil, nästa stigning) och COACH (nästa kurva, missade
  kurvor). Svep åt vänster eller höger, eller tryck på ett namn längst ner, för att byta skärm. Lägg sidan
  på hemskärmen för att använda den som en app.
  Anpassa med pennan högst upp: alla block från PC-widgeten kan läggas på telefonen (+ Add a block),
  x tar bort ett, - / + ändrar storleken, pilarna flyttar det; skärmar kan döpas om, flyttas, döljas,
  raderas eller läggas till (+ SCREEN). Done sparar; Reset går tillbaka till de fyra första skärmarna.
  Varje telefon har sina egna skärmar. Musikknapparna på telefonen styr datorns musik.
  Första gången kan Windows fråga om brandväggen: tillåt privata nätverk. Inget skickas till
  internet; värdena går bara via ditt hemnätverk. Tryck en gång på telefonskärmen när sidan har öppnats:
  då förblir den tänd (en gul ruta påminner om det).
- Lägga till: ett grönt + visas ovanför hörnet på varje del när musen är över den: det listar delarna
  som inte visas än, klicka på en för att lägga till den i den delen.
- Edit layout: dra blocken, dra hörnet ◢ på blocket under musen, eller märket - / + = storlek på just det blocket
  (50 till 300 %, klick på % = tillbaka till 100 %), x = ta bort det, dubbelklick = hel rad, högerklick på en mätare eller graf = två på samma
  rad, bromsbanner = dra för att placera den, knapparna - / + på den = storlek, kanterna = ändra
  storlek. Esc när du är klar.
- Kortkommandon: Ctrl+Alt+F8 layout | Ctrl+Alt+F9 visa/dölj | Ctrl+Alt+F10 avsluta.
- Mätaren WIND: du sedd ovanifrån, på väg uppåt; pilarna blåser från det håll vinden kommer ifrån.
  Rött = emot dig, gult = från sidan, grönt = skjuter på dig. Bredvid: HEADWIND,
  CROSSWIND FROM THE LEFT..., hastigheten samt mot-/medvinds- och sidodelen i km/h.
- TAKTIK (lopp):
  ATTACK = en cyklist nära dig som är klart snabbare än cyklisterna runt honom,
  visas bara i sitt eget block. GROUP AHEAD / GROUP BEHIND = lucka, storlek och om den krymper
  (grönt) eller växer (orange), med tiden tills du hinner ikapp. AT THE FRONT = tid i täten
  utan draft i en grupp (orange efter 30 s, ROTATE! efter 1 min) och andelen av turen på
  hjul. TEAM = lagkamraternas luckor (från lagkoden i TPV).
- Blocket MUSIC: titeln på låten som spelas och knapparna föregående / spela-pausa / nästa, för
  musik som Windows styr (YouTube eller YouTube Music i en webbläsare, Spotify...). Knapparna går
  att klicka på under en tur utan att lämna spelet. Även Ctrl+Alt+F1 föregående |
  Ctrl+Alt+F2 spela/pausa | Ctrl+Alt+F3 nästa. "Song title" bland de visade delarna döljer titeln,
  till exempel under en stream.
Texterna i widgeten är på engelska.

Läses automatiskt
- Ditt namn, din FTP, CP och W': från TPV:s loggar (Documents\TPVirtual\LogFiles).
  W'bal beräknas bara för din egen cyklist.
  W'bal-mätaren: över CP är den stora siffran tiden kvar till tomt (med din 5 s-effekt), under CP
  är det nivån med tiden till full. Grön, gul (under 50 %), orange (under 25 %), röd och blinkande
  (under 10 %). MAX 1 MIN / MAX 5 MIN: effekten du fortfarande kan hålla så länge. Vit pil: där
  insatsen började; röd markering: turens lägsta; streckat slut: förlorat till trötthet.
  "W'bal details" bland de visade delarna lägger till lägsta nivå och största tapp.
  ☰ > FTP, W' (kJ) och CP (W'BAL): - / + tvingar ett eget värde (visas i orange med SET), AUTO går
  tillbaka till värdet från TPV.
- Trötthet på långa lopp: efter de första 1000 kJ sjunker CP och W' lite för varje 1000 kJ av
  turen, och W' fylls på långsammare efter varje insats som tog hälften av den. Sent i ett lopp
  når W'bal inte längre 100 %, och översta raden visar "CP -x % (fatigue)".
  ☰ > RIDER > FATIGUE: AUTO lär sig din egen takt från dina turer (dina bästa insatser på 1 och
  5 min, utvilad jämfört med efter många kJ); den börjar på 3 % per 1000 kJ. - / + eller att skriva
  ett värde tvingar det. "Reset learning" (klicka två gånger) glömmer det inlärda. Sparas bara
  på din dator (durability.json).
- Åkdata: Documents\TPVirtual\Broadcast.
- Vägprofiler: ruttfiler som TPV har installerat, igenkända från GPS-positionen.
  Ett evenemangs rutt: om spelet inte har installerat den läser widgeten den när evenemanget
  öppnas, från evenemangets offentliga sida på tpvirtualhub.com (bara evenemangets och ruttens
  namn används). Den sparas inte: den raderas när evenemanget är slut.
  På andra vägar lär sig widgeten profilen medan du cyklar.

Om widgeten står kvar på "Waiting for game data" under en tur: kontrollera att mappen
Documents\TPVirtual\Broadcast innehåller en fil focus.json som uppdateras.

FRANÇAIS
--------
Un widget toujours au premier plan, affiché par-dessus la fenêtre de TrainingPeaks Virtual (TPV) :
jauge W'bal, puissance, draft et freinage, conseils de virage, profil de la route à venir,
prochaine montée avec son profil coloré selon la pente, graphiques. Il ne touche pas au jeu : il lit seulement les données que TPV publie.

Rien à installer
1. Conseillé : avant de décompresser, clic droit sur le fichier .zip > Propriétés > cochez
   « Débloquer » > OK. Sinon Windows peut demander une confirmation au premier lancement.
2. Décompressez le dossier TPVWidget où vous voulez (par exemple dans Documents).
3. Double-cliquez sur « Start TPV Widget.cmd ». Une fenêtre noire s'ouvre une seconde, puis le
   widget apparaît.
   Pour un raccourci : clic droit sur « Start TPV Widget.cmd » > Envoyer vers > Bureau.
Réglages, virages appris et profils de route appris restent dans ce dossier.
Mise à jour : proposée au lancement. Quand une version plus récente est publiée sur GitHub
(github.com/TPVwidgethud/tpv-widget), « Start TPV Widget.cmd » présente les nouveautés et demande : Install l'installe
et garde vos réglages, Not now démarre la version actuelle. Pour ne plus être sollicité : créez un fichier vide
nommé no-update.txt dans ce dossier.
Suppression : quittez le widget (☰ > Close widget) et supprimez le dossier.

Utilisation
- Lancez le widget de préférence avant TPV.
- Bouton ☰ en haut à droite du widget : onglets DISPLAY (profils et éléments affichés), LAYOUT,
  RIDER (FTP, W', CP : cliquez sur une valeur pour la taper) et OTHER. Un profil (Race, Climb, Training,
  Stream, Minimal) garde ses éléments affichés, sa disposition et sa position ; les changements vont dans le profil choisi.
- Déplacer : glissez ☰ pour déplacer la partie 1, et la poignée ✥ qui apparaît au-dessus du coin de la partie 2 ou 3 au survol de la souris,
  pour déplacer cette partie, sans passer par le menu. ☰ > LAYOUT > Lock positions masque les poignées
  pour que rien ne bouge par erreur.
- HUD du jeu (nouveau, éteint tant que vous ne l'allumez pas) : l'onglet HUD du menu (ou DISPLAY > GAME HUD) pose
  un HUD sur la fenêtre du jeu, ou double-cliquez sur « Start TPV HUD.cmd » pour n'avoir que le HUD, sans les
  fenêtres du widget (une icône TPV HUD près de l'horloge ouvre ses réglages ; Ctrl+Alt+F11 ouvre le menu sur le
  jeu). Il s'affiche pendant que vous roulez et que le jeu est la fenêtre de devant sur son écran, suit la taille de
  la fenêtre et se range quand vous utilisez les menus du jeu.
  Bandeau du haut, du bord gauche du jeu à sa minicarte : ligne de l'épreuve (nom, position, tour, groupes, distance,
  dénivelé, WATCHING, compte à rebours de votre prochain événement), meilleurs efforts sur 30 jours, jauge W'bal,
  8 valeurs, puissance / cardio / cadence, braquet virtuel et position tactique LEFT / RIGHT (lue sur l'indicateur du
  jeu lui-même, donc les boutons du vélo marchent aussi), une bande de valeurs au choix, et les barres W'bal,
  aspiration et frein. Aussi : les messages du coach, la phrase W'bal, les groupes autour de vous avec la tendance des
  écarts (en épreuve seulement), un cadran de vent sur celui du jeu, et la prochaine bosse dès 1 km avant son pied
  (longueur, pente moyenne, profil coloré, temps jusqu'au sommet à votre puissance du moment) ; si les meilleurs
  efforts sont affichés, la bosse se place dessous et ils ne gardent que les 2 plus proches d'un record.
  La flèche à côté du bouton menu du bandeau replie le HUD en une petite pastille (SHOW le fait revenir).
  « EDIT THE HUD ON THE GAME » (onglet HUD) : glissez une partie pour la déplacer, ses bords jaunes = largeur /
  hauteur, clic droit = la cacher ou l'afficher, double-clic = comme avant, DONE termine. Tailles, parties et valeurs
  se choisissent dans l'onglet HUD.
  La carte et la liste des coureurs proches du jeu restent visibles. Seules les touches + et - sont surveillées
  (braquet virtuel) quand le jeu est devant ; rien d'autre de ce que vous tapez n'est gardé.
- Résumé de sortie : quand le jeu enregistre le fichier de la sortie en fin de session, le widget affiche une
  carte récapitulative : durée, distance, dénivelé, puissance (moyenne, normalisée, intensité, TSS), cardio,
  un graphique de puissance coloré par zone, le temps par zone, les meilleurs efforts (en or quand un record
  sur 30 jours est battu) et quelques faits marquants (W'bal le plus bas, plus long effort au-dessus de la CP,
  temps en tête, note de freinage). L'image est enregistrée dans Documents\TPVirtual\Highlights pour la
  partager, et s'affiche aussi sur l'écran téléphone. « Last ride highlights » dans l'onglet OTHER la
  réaffiche ; la carte automatique se désactive avec « Ride highlights at the end ».
- Records sur 30 jours : votre meilleure puissance sur 5 s, 30 s, 1 min, 5 min et 20 min des 30 derniers
  jours, lue dans les fichiers de sortie que le jeu enregistre sur le PC (rien n'est envoyé nulle part). Le
  bloc « 30-day bests » les affiche en jauges, une par durée : remplie jusqu'au meilleur de la sortie en cours
  (watts et % du record, dorée à un nouveau record), un trait blanc là où vous en êtes, et le record avec sa date à droite. Battez-en un en course et un message
  « NEW 30-DAY BEST » avec des confettis apparaît par-dessus le jeu (et sur le téléphone), avec la nouvelle
  valeur. Désactivable avec « Record confetti ». Rien n'est fêté lors de votre toute première sortie, faute
  d'historique.
- Écran téléphone : ☰ > OTHER > Show on my phone affiche un QR code. Scannez-le avec un téléphone ou une
  tablette sur le même Wi-Fi que le PC : quatre écrans s'y affichent en direct : W'BAL (W'bal et
  puissance), GAPS (coureurs et groupes devant et derrière), ROUTE (distance, profil de la route, prochaine
  bosse) et COACH (prochain virage, virages ratés). Glissez à gauche ou à droite, ou touchez un nom en
  bas, pour changer d'écran. Ajoutez la page à l'écran d'accueil pour l'utiliser comme une app.
  Personnalisez avec le crayon en haut : tous les blocs du widget PC peuvent aller sur le téléphone
  (+ Add a block), x en retire un, - / + changent sa taille, les flèches le déplacent ; les écrans se
  renomment, se déplacent, se masquent, se suppriment ou s'ajoutent (+ SCREEN). Done enregistre ; Reset
  revient aux quatre écrans de départ. Chaque téléphone garde ses propres écrans. Les boutons musique du
  téléphone pilotent la musique du PC.
  La première fois, Windows peut poser une question sur le
  pare-feu : autorisez les réseaux privés. Rien ne part sur Internet : les valeurs ne circulent que sur
  votre réseau domestique. Touchez une fois l'écran du téléphone après avoir ouvert la page : il reste alors
  allumé (un rappel jaune le demande).
- Ajouter : un + vert apparaît au-dessus du coin de chaque partie au survol de la souris : il liste
  les éléments pas encore affichés, un clic en ajoute un à cette partie.
- Edit layout : glisser les blocs, tirer le coin ◢ du bloc sous la souris, ou son badge - / + = taille de ce bloc seul
  (50 à 300 %, clic sur le % = retour à 100 %), x = le retirer, double-clic = ligne entière, clic droit sur une jauge ou un
  graphique = deux sur la même ligne, bandeau de freinage = glisser pour le placer, boutons - / +
  dessus = taille, bords = redimensionner. Échap pour terminer.
- Raccourcis : Ctrl+Alt+F8 mise en page | Ctrl+Alt+F9 afficher/masquer | Ctrl+Alt+F10 quitter.
- Jauge WIND : vous, vu de dessus, roulant vers le haut ; les flèches soufflent depuis l'endroit
  d'où vient le vent. Rouge = contre vous, jaune = de côté, vert = dans le dos. À côté : HEADWIND,
  CROSSWIND FROM THE LEFT..., la vitesse, et les parts de face/dos et de côté en km/h.
- TACTIQUE (course) :
  ATTACK = un coureur proche nettement plus rapide que ceux qui l'entourent,
  affiché seulement dans sa case. GROUP AHEAD / GROUP BEHIND = écart, taille, et s'il se réduit
  (vert) ou s'agrandit (orange), avec le temps pour revenir. AT THE FRONT = temps passé à rouler
  sans abri dans un groupe (orange après 30 s, ROTATE! après 1 min) et la part de la sortie dans
  les roues. TEAM = les écarts de vos équipiers (d'après le code d'équipe dans TPV).
- Bloc MUSIC : titre du morceau en cours et boutons précédent / lecture-pause / suivant, pour la
  musique que Windows pilote (YouTube ou YouTube Music dans un navigateur, Spotify...). Les boutons
  se cliquent en roulant sans quitter le jeu. Aussi Ctrl+Alt+F1 précédent | Ctrl+Alt+F2
  lecture/pause | Ctrl+Alt+F3 suivant. « Song title » dans les éléments affichés masque le titre,
  par exemple en stream.
Les textes du widget sont en anglais.

Ce qui est lu automatiquement
- Votre nom, votre FTP, votre CP et votre W' : dans les journaux de TPV (Documents\TPVirtual\LogFiles).
  Le W'bal n'est calculé que pour votre coureur.
  Jauge W'bal : au-dessus du CP, le gros chiffre est le temps avant d'être vide (à votre puissance
  sur 5 s) ; en dessous, c'est le niveau avec le temps pour se recharger. Vert, jaune (sous 50 %),
  orange (sous 25 %), rouge et clignotant (sous 10 %). MAX 1 MIN / MAX 5 MIN : la puissance que vous
  pouvez encore tenir aussi longtemps. Flèche blanche : début de l'effort en cours ; trait rouge : le
  plus bas de la sortie ; bout hachuré : perdu à cause de la fatigue. « W'bal details » dans les
  éléments affichés ajoute le plus bas et la plus grosse baisse.
  ☰ > FTP, W' (kJ) et CP (W'BAL) : - / + force votre propre valeur (affichée en orange avec SET), AUTO
  revient à la valeur de TPV.
- La fatigue sur les sorties longues : après les 1000 premiers kJ, le CP et le W' baissent un peu
  pour chaque tranche de 1000 kJ, et le W' se recharge plus lentement après chaque effort qui en a
  pris la moitié. En fin de course, le W'bal ne remonte plus à 100 %, et la ligne du haut affiche
  « CP -x % (fatigue) ».
  ☰ > RIDER > FATIGUE : AUTO apprend votre propre baisse à partir de vos sorties (vos meilleurs
  efforts de 1 et 5 min, frais comparés à ceux faits après beaucoup de kJ) ; il part de 3 % par
  1000 kJ. - / + ou une valeur tapée la force. « Reset learning » (deux clics) efface ce qui a été
  appris. Conservé uniquement sur votre PC (durability.json).
- Les données de course : Documents\TPVirtual\Broadcast.
- Le profil des routes : fichiers de route installés par TPV, reconnus par la position GPS.
  Route d'un événement : si le jeu ne l'a pas installée, le widget la lit à l'ouverture de
  l'événement sur sa page publique tpvirtualhub.com (seuls les noms de l'événement et de la route
  sont utilisés). Elle n'est pas conservée : elle est effacée à la fin de l'événement.
  Sur les autres routes, le widget apprend le profil en roulant.

Si le widget reste sur « Waiting for game data » pendant une sortie : vérifiez que le dossier
Documents\TPVirtual\Broadcast contient un fichier focus.json qui se met à jour.

# LMS-scenes

Lyrion Music Server plugin. An automation is a name and an ordered list of steps. It runs on a player from the Extras menu, from a preset, at a set time, or when playback, power, the sync group, or the current track changes. A `scene://` address runs the automation and leaves the current queue in place.

In the interface the plugin is named Automations in English and Automatisations in French. The names of the steps are French.

Version 0.2.1.

JS Arcand assisted by Grok.

[Lire en français](#français)

## Requirements

Lyrion Music Server 8.0 or later.

## Installation

Copy the `Scenes` folder into the Lyrion Plugins folder, then restart the server. The folder keeps the name `Scenes`, with `install.xml` at its root.

Once this repository is published, the plugin can also be installed from the server. In Settings → Plugins, add this address under additional repositories:

https://raw.githubusercontent.com/jsarcand/LMS-scenes/main/repo.xml

## Usage

The server keeps up to 50 automations in the `plugin.scenes` preferences. Each one has a name, an optional description, and up to 20 steps. A branching step holds at most 12 steps on each side. Branches stay on one level.

The same automation on the same player is skipped when it ran less than 0.4 seconds ago. The name appears briefly on the player.

### Starting an automation

- **Extras.** The menu lists the names. Choosing one runs it on that player.
- **Preset.** A preset address `scene://` plus the automation id runs it. `playlist play`, `load` and `resume` of that address run the automation and leave the queue. With a query `alt` (another id) and `from` (an hour from 0 to 23), the other automation runs from that hour until the end of the day, in local time.
- **Preset button.** A key `preset_` or `playPreset_` whose stored address starts with `scene:` is handled the same way.
- **Command.** `scenes run` and the id, sent to a player.
- **Clock.** A local hour and minute, on one player. If that player is absent, the first player known to the server is used, group players aside. Each clock runs once during that minute. At most 20 clocks.
- **Player event.** Playback starts, playback stops, the player powers off, it joins a sync group, or it leaves one. A pause stays in the same session. A full stop waits one second, and is dropped when the player powers off or plays again. The same player and event is ignored for the next 3 seconds. Group players are left out of these events. An empty player field means every player.
- **Track.** On a new song, when the title, artist, genre or playlist contains a text. The match ignores case. An empty text matches nothing. Each track fires that trigger once. The player can be limited to one. The automation name and the current track are shown. Player events and track triggers together stop at 40.

Playback starts at the beginning of a session, including a resume. A later song in that session still runs track triggers, and stays in the same session.

### Steps

The catalogue is grouped as Lecture, Platine, Synchroniser, Transférer, Enchaînement and Autres.

**Playback.** Silence pauses every playing player. Pause, Play or pause, Play, and Stop act on this player. Shuffle (off, titles or albums) and repeat (off, this title or the whole list) are written on the sync master. Play a favorite plays that favorite. Browse plays the next, previous or random item of a named favorite list and shows the name. Volume sets a level, or raises or lowers it by a step, and keeps the result between a floor and a ceiling from 0 to 100. Volume is this player's volume.

**Player.** Power on and Power off act on this player. Power off all, Power off the others, and Power off all except one turn those players off and leave their queues. If the exception is empty, this player is the one kept. Sleep sets the sleep timer from 0 to 240 minutes. Silence and the power-off steps skip players whose model is a group.

**Synchronize.** Join the last player that was powered on. Join a player that is playing. Bring every other player here. Leave the group and keep playback. Group with a chosen player: when this player is already in a group it leaves and keeps playback; otherwise it joins that player, or that player's group. The player list for Group with and for transfer includes group players.

**Transfer.** Transfer to hands this queue to the chosen player. That player powers on and resumes when this one was playing, then this player is cleared and powered off. Retrieve from does the reverse: the chosen player is cleared and powered off, and this player receives the queue. When the two already share a group, the one that yields leaves, is cleared and powered off, and the other keeps the music. A group player is powered off and back on around the move.

**Flow.** Condition runs one branch or the other, Si vrai or Sinon. Up to 12 tests, joined by all of them or by any one. Each test can be reversed. Wait holds the next step for 0 to 600 seconds. Notification shows a text on the player for about five seconds, and asks Material Skin to show the same text. An empty text is shown as Prête. A/B toggle runs state A or state B, then switches and keeps the new state after a restart. A name shares one toggle between automations. With no name, the key is the automation id.

`{player}`, `{title}`, `{artist}`, `{album}`, `{genre}` and `{playlist}` are filled in a notification and in a call. In the call address, those values are escaped.

**Call.** GET or POST to an http or https address, with an optional body. A body that starts with `{` or `[` is sent as JSON. The request times out after about 5 seconds. An optional pause of 0 to 30 seconds follows a request that was sent.

**Lists for Browse.** Up to 30 lists, 40 favorite ids each, kept in the same preferences. Each player keeps a place in each list. A reset of 0 keeps that place. A reset from 1 to 10080 minutes (7 days) starts over after the delay: next at the first item, previous at the last, random anywhere. Next and previous wrap. Random skips the item just played when the list has more than one. An unknown list shows Liste inconnue. An empty list shows Liste vide.

### Conditions

A condition can name another player. The tests then use that player.

- The sun is down. The test uses the latitude and longitude saved with the triggers. Down is below the horizon, with a 0.833° margin. An empty position makes the test false.
- The player is synchronized, or it is synchronized with a chosen player.
- A local time range. A range that crosses midnight is allowed. The start is included and the end is excluded.
- A weekday.
- Playing, paused or stopped.
- Power on or off.
- Volume above or below a value. An equal volume matches neither.
- The title, artist, genre or playlist contains a text, without regard to case.
- The source, read from the track address: Spotify, TIDAL, Qobuz, Deezer, YouTube, AirPlay, Bluetooth, a file, a radio (an http address), or anything else.
- The state of a named A/B toggle.
- A subwoofer mode. The test reads the mode stored by the Bluetooth plugin for one device id. With no stored mode, the test is false.
- The player is present on the server. A player the server still lists counts as connected.

### Editing

Editing goes through the `scenes` commands: `items`, `modules`, `players`, `favorites`, `save`, `delete`, `lists`, `clocks`, `doors`, `toggles`, `toggle`, `now`, `tracktest`, `condtest`, `menu` and `run`. The same commands power the settings page: Settings → Advanced/Plugins → Automations. In standard Material Skin, open the plugin settings for Automations. Notification is the Material Skin call in this plugin (`material-skin send-notif`).

Another plugin can add a step with `Plugins::Scenes::Plugin->addModule`.

## Français

Plugin pour Lyrion Music Server. Une automatisation est un nom et une liste ordonnée d'étapes. Elle se lance sur une platine depuis le menu Extras, depuis un préréglage, à une heure fixe, ou quand la lecture, l'alimentation, le groupe ou le titre en cours change. Une adresse `scene://` lance l'automatisation et laisse la file en place.

Dans l'interface, le plugin s'appelle Automatisations. Les noms des étapes sont en français.

Version 0.2.1.

JS Arcand, assisté par Grok.

[Read in English](#lms-scenes)

### Prérequis

Lyrion Music Server 8.0 ou plus récent.

### Installation

Copier le dossier `Scenes` dans le dossier Plugins de Lyrion, puis relancer le serveur. Le dossier garde le nom `Scenes`, avec `install.xml` à sa racine.

Une fois le dépôt publié, le plugin s'installe aussi depuis le serveur. Dans Réglages → Greffons, ajouter cette adresse aux dépôts supplémentaires :

https://raw.githubusercontent.com/jsarcand/LMS-scenes/main/repo.xml

### Utilisation

Le serveur garde jusqu'à 50 automatisations dans les préférences `plugin.scenes`. Chacune a un nom, une description facultative, et jusqu'à 20 étapes. Une étape qui branche en contient au plus 12 de chaque côté. Les branches restent sur un seul niveau.

La même automatisation sur la même platine est ignorée si elle a déjà tourné il y a moins de 0,4 s. Le nom s'affiche brièvement sur la platine.

### Lancer une automatisation

- **Extras.** Le menu liste les noms. Le choix lance l'automatisation sur cette platine.
- **Préréglage.** L'adresse `scene://` suivie de l'identifiant lance l'automatisation. `playlist play`, `load` et `resume` de cette adresse la lancent et laissent la file. Avec `alt` (un autre identifiant) et `from` (une heure de 0 à 23), l'autre automatisation part de cette heure jusqu'à la fin de la journée, en heure locale.
- **Touche de préréglage.** Une touche `preset_` ou `playPreset_` dont l'adresse enregistrée commence par `scene:` est traitée de la même façon.
- **Commande.** `scenes run` et l'identifiant, envoyés à une platine.
- **Horloge.** Une heure et une minute locales, sur une platine. Si cette platine est absente, la première platine connue du serveur est utilisée, hors platines de groupe. Chaque horloge part une fois dans cette minute. Au plus 20 horloges.
- **Événement de platine.** La lecture commence, la lecture s'arrête, la platine s'éteint, elle rejoint un groupe, ou elle le quitte. Une pause reste dans la même session. Un arrêt complet attend une seconde, et il tombe si la platine s'éteint ou se remet à jouer. La même platine et le même événement sont ignorés pendant les 3 secondes suivantes. Les platines de type groupe restent hors de ces événements. Un champ platine vide vise toutes les platines.
- **Titre.** À un nouveau morceau, quand le titre, l'artiste, le genre ou la liste de lecture contient un texte. La casse est ignorée. Un texte vide ne correspond à rien. Chaque morceau lance ce déclencheur une fois. La platine peut être limitée à une seule. Le nom de l'automatisation et le morceau en cours s'affichent. Les événements de platine et les déclencheurs de titre s'arrêtent ensemble à 40.

La lecture commence au début d'une session, y compris une reprise. Un morceau suivant dans cette session lance encore les déclencheurs de titre, et reste dans la même session.

### Étapes

Le catalogue est groupé en Lecture, Platine, Synchroniser, Transférer, Enchaînement et Autres.

**Lecture.** Silence met en pause chaque platine qui joue. Pause, Lecture ou pause, Jouer et Arrêt agissent sur cette platine. Lecture aléatoire (désactivé, titres ou albums) et Répéter (désactivé, ce titre ou toute la liste) s'écrivent sur le maître du groupe. Lire un favori joue ce favori. Parcourir joue l'élément suivant, précédent ou aléatoire d'une liste nommée, et en affiche le nom. Volume fixe un niveau, ou le monte ou le baisse d'un pas, et reste entre un plancher et un plafond de 0 à 100. Le volume est celui de cette platine.

**Platine.** Allumer et Éteindre agissent sur cette platine. Tout éteindre, Éteindre les autres et Éteindre tout sauf éteignent ces platines et laissent leurs listes. Si l'exception est vide, cette platine est celle qui reste. Veille règle la minuterie de 0 à 240 minutes. Silence et les extinctions laissent de côté les platines dont le modèle est un groupe.

**Synchroniser.** Rejoindre le dernier allumé. Rejoindre ce qui joue. Tout le monde ici. Quitter le groupe et garder la lecture. Groupe avec une platine choisie : si cette platine est déjà dans un groupe, elle le quitte et garde sa lecture ; sinon elle rejoint la platine choisie, ou le groupe de celle-ci. La liste des platines pour Groupe avec et pour le transfert comprend les platines de groupe.

**Transférer.** Transférer à envoie la file en cours à la platine choisie. Celle-ci s'allume et reprend si quelque chose jouait, puis cette platine est vidée et éteinte. Récupérer de fait l'inverse : la platine choisie est vidée et éteinte, et cette platine reçoit la file. Si les deux partagent déjà un groupe, celle qui cède le quitte, est vidée et éteinte, et l'autre garde la musique. Une platine de type groupe est éteinte puis rallumée autour du transfert.

**Enchaînement.** Condition joue une branche ou l'autre, Si vrai ou Sinon. Jusqu'à 12 tests, réunis par tous ou par un seul. Chaque test peut être inversé. Attendre retient l'étape suivante de 0 à 600 secondes. Notification affiche un texte sur la platine pendant environ cinq secondes, et demande à Material Skin d'afficher le même texte. Un texte vide s'affiche comme Prête. Bascule A/B joue l'état A ou l'état B, puis passe à l'autre et conserve le nouvel état après un redémarrage. Un nom partage une bascule entre des automatisations. Sans nom, la clé est l'identifiant de l'automatisation.

`{player}`, `{title}`, `{artist}`, `{album}`, `{genre}` et `{playlist}` sont remplis dans une notification et dans un appel. Dans l'adresse de l'appel, ces valeurs sont échappées.

**Appel.** GET ou POST vers une adresse http ou https, avec un corps facultatif. Un corps qui commence par `{` ou `[` part en JSON. La requête expire après environ 5 secondes. Une pause facultative de 0 à 30 secondes suit une requête qui a été envoyée.

**Listes de Parcourir.** Jusqu'à 30 listes, 40 identifiants de favoris chacune, dans les mêmes préférences. Chaque platine garde sa place dans chaque liste. Une remise à zéro de 0 garde cette place. Une remise de 1 à 10080 minutes (7 jours) reprend après le délai : suivant au premier, précédent au dernier, aléatoire n'importe où. Suivant et précédent bouclent. L'aléatoire saute l'élément qui vient d'être joué quand la liste en a plus d'un. Une liste inconnue affiche Liste inconnue. Une liste vide affiche Liste vide.

### Conditions

Une condition peut nommer une autre platine. Les tests utilisent alors cette platine.

- Le soleil est couché. Le test utilise la latitude et la longitude enregistrées avec les déclencheurs. Couché veut dire sous l'horizon, avec une marge de 0,833°. Une position vide rend le test faux.
- La platine est synchronisée, ou elle est synchronisée avec une platine choisie.
- Une plage horaire locale. Une plage qui passe minuit est admise. Le début est inclus et la fin est exclue.
- Un jour de la semaine.
- Lecture, pause ou arrêt.
- Allumée ou éteinte.
- Volume au-dessus ou au-dessous d'une valeur. Un volume égal ne correspond à aucun des deux.
- Le titre, l'artiste, le genre ou la liste de lecture contient un texte, sans tenir compte de la casse.
- La source, lue dans l'adresse du morceau : Spotify, TIDAL, Qobuz, Deezer, YouTube, AirPlay, Bluetooth, un fichier, une radio (une adresse http), ou autre.
- L'état d'une bascule A/B nommée.
- Un mode de caisson. Le test lit le mode enregistré par le plugin Bluetooth pour un identifiant d'appareil. Sans mode enregistré, le test est faux.
- La platine est présente sur le serveur. Une platine que le serveur liste encore compte comme connectée.

### Édition

L'édition passe par les commandes `scenes` : `items`, `modules`, `players`, `favorites`, `save`, `delete`, `lists`, `clocks`, `doors`, `toggles`, `toggle`, `now`, `tracktest`, `condtest`, `menu` et `run`. Ces commandes alimentent la page de réglages : Réglages → Avancé/Plugins → Automatisations. Dans Material Skin standard, ouvrir les réglages du plugin Automatisations. La notification est l'appel à Material Skin dans ce plugin (`material-skin send-notif`).

Un autre plugin peut ajouter une étape avec `Plugins::Scenes::Plugin->addModule`.

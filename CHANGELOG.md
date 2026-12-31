# Changelog

## Non publié

### Ajouts
- **La lecture survit à une fermeture.** La file, le titre en cours, la position, l'aléatoire et la radio sont gardés dans `playback-state.json`. Au lancement, Echo reprend en pause, sans réseau. Le premier appui sur Lecture repart au même endroit. La sauvegarde a lieu à chaque changement, toutes les 10 s pendant la lecture et au passage en arrière-plan.
- **Sets YouTube.** La recherche montre une étagère « Sets · YouTube » : vidéos de 20 min à 6 h, avec miniature, chaîne et nombre de vues. Un set se lit en flux HLS, audio seul. Il ne passe ni par les torrents, ni par la fabrication d'un fichier, ni par l'AutoMix. Il reste hors des mix, des goûts et des scrobbles.
- **Mode de transition AutoMix DJ.** Réglages › Lecture › Transitions propose Fondu, AutoMix ou AutoMix DJ, sur iPhone, iPad, Mac et Apple TV. L'ancien réglage AutoMix est repris.
  - La transition est préparée à l'avance dans un seul fichier (`Caches/Monochrome/DJ`), puis lancée pendant que le titre en cours s'efface en 20 ms.
  - Le titre affiché, les paroles, les statistiques et le scrobble changent au drop. Suivant pendant la transition va droit au drop ; un retour en arrière rouvre le titre en cours.
  - Restent dans le dossier le fichier en cours, le suivant, et pendant 20 s ceux qu'on vient de quitter. Il est vidé au lancement.
  - Un titre commencé en streaming y a droit dès que son fichier est complet, si le son est exactement le même. Après un déplacement dans un FLAC ou un MP3 en streaming, AutoMix prend la main : la position n'est plus assez précise.
  - Si la sortie audio prépare le son très à l'avance (AirPlay, par exemple), Echo le mesure et lance la transition plus tôt, ou la laisse à AutoMix.
  - Rien n'est analysé quand l'appareil chauffe.
  - Pendant une boucle, l'écran verrouillé suit le temps affiché dans l'app.
  - Un titre que le DJ a baissé passe son niveau au suivant, qui revient au sien en douceur (1 dB en 10 s).
  - Les sets, les titres tirés d'une image disque ou lus depuis le flux de YouTube, et ceux de moins de 90 s ou de plus de 10 min restent à AutoMix. AutoMix prend aussi la main si la transition n'est pas prête 125 s avant la fin (jusqu'à 60 s avant la fin pour un titre court).
  - **Douze façons de passer d'un titre à l'autre :** rencontre, long mélange, échange de basses sur le drop, boucles de plus en plus courtes, voix annoncée, boucle du titre suivant, réponses du titre suivant sur le rythme en cours, sortie en écho, double drop, faux drop, montée du titre en cours qui finit sur le drop du suivant, et platine freinée à la main. À part la rencontre, jamais deux fois la même d'affilée et trois sur dix au plus, quatre quand elle en remplace une qui ne convient pas. Les courtes alternent avec les longues.
  - **La rencontre.** Echo compare toutes les phrases des deux titres et cherche celles qui vont le mieux ensemble : kicks, notes, voix, énergie.
    - Le kick du suivant se glisse sous le titre en cours. Au tournant d'une phrase il prend la basse, et le titre en cours continue par-dessus pendant 16, 24 ou 32 temps. Il part là où le suivant tient seul, ou au moment où il s'ouvre.
    - La rencontre dure de 12 à 32 s selon les titres, 40 s au plus quand le titre en cours attend que le suivant s'ouvre. Le titre affiché change quand le suivant prend la main.
    - Au besoin, le titre en cours monte ou descend d'un demi-ton pendant que son tempo change, hors des voix.
    - Le moment commun doit être un sommet : plus fort que ce qu'on entendait, avec plus de frappes ou plus d'aigus, sans creux quand la basse change de main. Sinon, un autre endroit est essayé, puis une autre transition (six essais en tout).
  - **Le long mélange.** Les deux titres jouent ensemble pendant 48, 64 ou 80 temps avant le drop, sur le kick du titre en cours. La mélodie du suivant monte pendant que l'autre s'efface. Une seule voix à la fois : un rappel du titre en cours, ou une annonce du suivant. Sans voix utilisable (l'Apple TV ne sait pas l'isoler), c'est la boucle la plus reconnaissable du titre en cours qui revient.
  - **Rencontre ou long mélange ?** Quand les deux sont possibles, la rencontre passe le plus souvent en premier, un peu moins après deux rencontres de suite. Si ses essais sont refusés, le long mélange reste dans la liste.
  - **Tempos éloignés.** Entre 8 et 15 % d'écart, seule la rencontre est permise : les deux titres changent de tempo ensemble, sur 24 ou 32 temps, jamais un titre tout seul. Sans rencontre possible, ou au-delà de 15 %, c'est AutoMix. L'écho, le frein et les coupes sur le drop ne servent plus à cacher un changement de tempo.
  - **Drops nus.** Certains drops n'amènent d'abord que le kick et la basse. La mélodie du titre en cours reste alors au-dessus, sans ses basses, jusqu'à ce que le morceau se remplisse (32 temps au plus). Si elle ne peut pas rester, le suivant entre là où il est plein.
  - **Faux drop.** Il n'est proposé que si le vrai drop est plein, et la mélodie du titre en cours tient jusqu'à la dernière mesure quand les tonalités s'accordent.
  - **Fin molle avant un drop puissant.** Le DJ joue la montée : un kick simple entre de loin, frappe de plus en plus serré, et le titre en cours sature peu à peu sans monter de niveau.
  - **Réponses et coup de frein.** Dans les réponses, le kick et la basse restent ceux du titre en cours jusqu'à 4 temps du drop. Le frein dure un temps au plus, avec au moins 8 temps de montée du suivant dessous. Les deux sont écartés quand les tonalités sont trop éloignées.
  - **Double drop.** Il accepte jusqu'à 6 % d'écart de tempo, et les deux montées s'entendent ensemble pendant 32 temps au moins. Il reste rare.
  - La basse disparaît 4, 8 ou 16 temps avant le drop, jamais plus (sauf dans un break du titre en cours lui-même). Un titre n'est pas retiré moins de 64 temps après son propre drop. Si son rythme s'arrête trop tôt, ses 16 derniers temps tournent en boucle.
  - Tous les titres entrent au même volume perçu, et le titre en cours n'est jamais baissé de plus de 2,5 dB pour laisser paraître le drop plus fort (jamais avant une rencontre).
  - Le drop d'un titre est pris là où son plein son commence, basses comprises, et sur le début de sa phrase. Un drop dont la première mesure est faible est écarté.
  - Un titre dont le tempo flotte un peu est suivi temps par temps. Une grille calée à côté du kick, ou sur le contretemps, est corrigée. Un titre sans kick net reste à AutoMix.
  - **Chaque transition est contrôlée avant d'être jouée :** kicks calés, une seule basse, une seule voix, notes qui s'accordent quand les deux mélodies se superposent, niveau du drop, trous, clics, boucles à côté du temps. Un défaut, et une autre est essayée, puis AutoMix. Celle qui remplace peut partir plus tôt que la première, si on a encore le temps. Une rencontre déjà prête est gardée quand le temps manque pour en comparer d'autres.
  - **Préparer pour le DJ**, dans le menu « … » d'une playlist et dans le menu de sa vignette : Echo analyse ses titres à l'avance, un par un. L'avancement s'affiche sous le nom de la playlist, avec « Arrêter » (dans le menu sur Apple TV).
    - Seuls les titres dont le fichier complet est sur l'appareil sont analysés : téléchargés, complets dans le cache d'écoute, ou lus depuis YouTube ou SoundCloud et gardés. Rien n'est téléchargé. Les titres absents sont passés et comptés.
    - Un titre dont la vidéo YouTube n'est plus connue d'Echo compte comme absent, même si son fichier est encore dans le cache. Un titre déjà analysé dans le cache d'écoute, puis téléchargé, est analysé une nouvelle fois.
    - Ce qui est déjà analysé n'est pas refait. Un titre sans rythme régulier est essayé à chaque préparation.
    - La lecture passe avant : l'analyse en cours s'arrête quand le DJ prépare une transition, puis reprend. Elle attend aussi quand l'appareil est chaud ou que l'app est en arrière-plan. L'écran reste allumé pendant la préparation.
    - Si une analyse ne peut pas être enregistrée (disque plein), la préparation s'arrête et le dit. Elle s'arrête aussi si la playlist est supprimée.
    - Ce qui est fait est gardé si l'app est fermée. La tonalité trouvée sert aussi à « Enchaîner ».
  - **Nombre d'analyses gardées**, dans Réglages › Analyses du DJ : 100, 500, 1 000, 3 000 ou toutes, avec leur nombre et la place prise. 1 000 par défaut, soit environ 60 Mo : assez pour une grande playlist, là où 100 obligeaient à refaire les premiers titres. Au-delà, les moins récemment utilisées sont effacées. Avec « Toutes », l'app n'en efface aucune, même quand le titre n'est plus sur l'appareil. « Effacer les analyses » les supprime après confirmation.
  - Les analyses sont dans `Application Support/Monochrome/DJAnalyses`, hors sauvegarde. Le système et « Vider le cache » n'y touchent pas. Celles de `Caches/Monochrome/DJ/analysis` y sont déplacées au premier lancement. Sur Apple TV, elles restent dans `Caches`, seul endroit permis : le système peut les effacer s'il manque de place. Seules celles d'une ancienne version de l'analyse sont supprimées d'office. Elles contiennent maintenant les notes et le rythme de chaque temps : celles déjà faites sont refaites une fois. Une analyse faite sans détecteur de voix (refusé en arrière-plan) est refaite plus tard.
  - Les gros tampons audio sont rendus au système dès la fin de chaque étape.
  - Un fichier au-delà de 96 kHz reste à AutoMix (trop de mémoire), comme un fichier abîmé dont la lecture s'arrête avant la fin : le titre aurait été raccourci sans prévenir. La place demandée sur le disque suit la fréquence du titre et la durée de la transition.
  - Si le système refuse d'isoler la voix, seule une phrase déjà sans musique est annoncée.
  - Quand aucune transition n'est possible et que les titres se suivent simplement, le blanc entre eux n'est plus allongé de 55 ms par ce mode.
  - Ce que le DJ coupe au début ou à la fin d'un titre ne compte pas comme un abandon dans les mix.
- **Bouton « Enchaîner ».** Il est dans le menu « … » des playlists et des playlists Deezer, dans le menu des téléchargements, et à côté d'« Aléatoire » sur Titres aimés et Historique. Les titres sont rangés par tempo (le double et la moitié comptent comme proches) et par énergie, en vague, sans saut brusque. Le tempo vient de Deezer quand il le donne, sinon des analyses de l'AutoMix. Il est gardé dans `track-tempo.json`.
- **Tempo mesuré par Echo.** Deezer ne donne presque jamais le BPM de la techno (3 titres sur 257 vérifiés). Echo mesure donc lui-même le tempo et l'énergie sur l'extrait de 30 s de Deezer, une seule fois par titre, en Wi-Fi seulement (environ 500 Ko). Un tempo lu aux deux tiers est corrigé (103 devient 155), et un tempo lu à la moitié compte comme le vrai.
  - Une nouveauté nettement plus lente que les titres écoutés en entier est écartée des mix, dans les mêmes cas que les titres trop doux.
  - « Enchaîner » et l'ordre des mix du jour profitent de ces tempos.
- **Les mix sont déjà enchaînés.** « Faits pour vous » et « J'ai envie de… » sont rangés d'office dans l'ordre d'« Enchaîner » : la liste affichée est celle qui est jouée, y compris avec Siri ou une fois enregistrée comme playlist. Leur bouton « Enchaîner » disparaît.
  - Énergie et Fête montent toujours, Détente s'apaise toujours. Les autres suivent la vague d'une playlist.
  - Les tempos inconnus sont cherchés avant de ranger le mix : chez Deezer, puis sur les extraits de 30 s, en Wi-Fi seulement (40 par mix et 120 par jour au plus). « J'ai envie de… » peut prendre une dizaine de secondes de plus. En boucle et Favoris s'affichent tout de suite : leur ordre est revu juste après, à l'ouverture de l'accueil ou du mix.
- **Les titres qui s'accordent se suivent.** « Enchaîner » et l'ordre des mix par ambiance tiennent compte de la tonalité : à tempo et énergie proches, un titre qui partage les notes du précédent passe devant, un titre qui jure passe derrière. Le tempo et l'énergie restent prioritaires.
  - La tonalité vient du fichier quand AutoMix ou AutoMix DJ l'analyse, sinon de l'extrait de 30 s de Deezer, dans le même téléchargement que le tempo. Elle est gardée avec sa confiance dans `track-tempo.json` ; les anciens fichiers sont relus sans perte.
  - Une tonalité douteuse, fréquente en techno (un extrait sur deux), compte comme inconnue : ni bonus ni malus.
  - Les titres déjà mesurés l'apprennent peu à peu, à l'ouverture d'une page qui a « Enchaîner », en Wi-Fi seulement : 40 extraits par page (environ 20 Mo) et 120 par jour (environ 60 Mo) au plus.

### Changements
- **« Faits pour vous » change vraiment chaque jour.**
  - Echo garde les 3 derniers tirages de chaque mix (`personal-mixes-3.json`) et fait passer d'autres titres devant. En boucle reprend 8 titres de la veille au plus, Favoris 15, Énergie et Détente 6, Découvertes 3, sauf s'il n'y a pas assez de titres.
  - Quand peu de titres tournent, En boucle ajoute ceux écoutés une fois récemment et ceux gardés des artistes du moment.
  - Favoris est renouvelé chaque jour, et non plus chaque lundi.
  - Les mix sont refaits au retour dans l'app et à minuit, même si l'accueil est resté ouvert.
- **Mix plus proches des goûts.**
  - Un titre abandonné avant 40 % sort des mix pendant 30 jours et compte contre son artiste. S'il est aimé, il perd seulement des places.
  - Echo compare le volume moyen des titres (donné par Deezer) à celui des titres écoutés en entier. Les nouveautés nettement plus douces sont écartées, sauf en Détente, Concentration et Mélancolie, autour d'un artiste ou avec un genre du catalogue choisi.
  - « J'ai envie de… » avec une ambiance seule part des sous-styles de l'auditeur, plus des radios Deezer. La même demande donne un autre mix le lendemain.
  - Nouveautés et « Nouveautés pour vous » partent des artistes écoutés, aimés ou suivis ces 4 derniers mois (24 au plus), puis de 16 artistes proches des préférés du moment. Avant, tous les artistes suivis passaient d'abord, même ceux d'un vieil import plus jamais écoutés. Sur les 12 sorties du mix, 4 au plus sont gardées pour des artistes proches.
  - Les artistes écoutés sur SoundCloud et les DJ des sets YouTube comptent maintenant dans les goûts, donc dans Nouveautés et Découvertes. Echo les cherche par leur nom sur Deezer et vérifie qu'au moins un de leurs artistes proches est dans l'univers de l'auditeur, pour écarter les homonymes et les chaînes (« Boiler Room »). Le résultat est gardé dans `named-artists.json`.
- **Mix « Faits pour vous ».** Ils suivent maintenant ce qui est écouté dans Echo :
  - les likes, suivis et playlists importés pèsent moins quand les écoutes dans Echo augmentent ;
  - Favoris, Énergie et Détente écartent les titres seulement importés d'artistes jamais écoutés dans Echo ;
  - Énergie et Détente partent des sous-styles de l'auditeur (hard techno, schranz, acid…) plutôt que de radios d'humeur génériques ;
  - Découvertes reste dans les genres de l'auditeur, part de 8 artistes, limite chaque radio à 8 titres et pénalise les versions « sped up », « nightcore » et « slowed » ;
  - 2 morceaux de plus de 15 min au plus dans En boucle et Favoris.
- **AutoMix.** Le premier drop du titre suivant et la fin du dernier pic du titre en cours tombent sur le changement de basses, calés sur les mesures. Fini le silence après la transition et le titre suivant qui repart mou.

### Corrections
- Un appel reçu juste avant une transition AutoMix ne laisse plus le titre suivant démarrer pendant l'appel. Reçu pendant un fondu ou un mélange, il le termine, comme Pause : la lecture reprend sur le nouveau titre seul.
- Le volume réglé dans Echo s'applique aussi pendant les secondes qui précèdent une transition.
- La durée affichée d'un titre ralenti par AutoMix est celle de son fichier.
- En boucle ne disparaît plus en début de mois.
- La barre de volume marche avec une sortie Bluetooth sur iPad. Si le système refuse, Echo règle son propre niveau.

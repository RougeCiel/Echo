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
  - Douze façons de passer d'un titre à l'autre : échange de basses sur le drop, boucles de plus en plus courtes, voix annoncée, boucle du titre suivant, réponses entre les deux titres, sortie en écho, double drop, faux drop, montée du titre en cours qui finit sur le drop du suivant, platine arrêtée à la main, long mélange, et rencontre. Quand deux titres ont une bonne rencontre, elle passe le plus souvent en premier. Les autres : jamais deux fois la même d'affilée, trois sur dix au plus, et les courtes alternent avec les longues.
  - La basse disparaît 4, 8 ou 16 temps avant le drop, jamais plus (sauf dans un break du titre en cours lui-même). Un titre n'est pas retiré moins de 64 temps après son propre drop. Si son rythme s'arrête trop tôt, ses 16 derniers temps tournent en boucle.
  - Tous les titres entrent au même volume perçu, et le titre en cours n'est jamais baissé de plus de 2,5 dB pour laisser paraître le drop plus fort.
  - Chaque transition est contrôlée avant d'être jouée (calage des kicks, une seule basse, niveau du drop face à ce qu'on entendait, trous). Un défaut, et une autre est essayée, puis AutoMix. Les analyses sont gardées dans `Caches/Monochrome/DJ/analysis` (100 titres).
  - Un titre dont le tempo flotte un peu est suivi temps par temps. Une grille calée à côté du kick, ou sur le contretemps, est corrigée. Un drop posé sur une demi-phrase reste à sa place. Un titre sans kick net reste à AutoMix.
  - Le drop d'un titre est pris là où son plein son commence, basses comprises, et sur le début de sa phrase. Les arrêts du kick, même courts, aident à la trouver, et il faut au moins deux repères d'accord pour déplacer un drop. Un drop dont la première mesure est faible est écarté.
  - Une boucle prise plus tôt dans le titre en cours, pendant que son tempo change, est relue dans le fichier et recalée sur ses propres kicks. Le contrôle compare ses kicks à ceux d'avant et refuse au-delà de 6 ms. En fin prolongée, les réponses entre les deux titres restent dans la boucle.
  - La rencontre : Echo cherche, parmi toutes les phrases des deux titres, celles qui donnent ensemble le moment le plus fort : il calcule d'avance le niveau, le nombre de frappes et l'aigu des deux réunis, face à chaque titre seul, et n'essaie que là où les kicks, les notes et les voix vont ensemble. Le rythme reconnaissable d'un titre est choisi de préférence. Le kick du suivant se glisse d'abord sous le titre en cours, sans sa basse ; au tournant de la phrase il prend la basse, et le titre en cours continue par-dessus pendant 16 ou 32 temps, puis part morceau par morceau. Avant le passage, les boucles du suivant changent : jamais les mêmes 8 temps plus de deux fois de suite (sauf une entrée de 16 temps, faite de deux fois les mêmes). Au besoin, le titre en cours est monté ou baissé d'un demi-ton pendant que son tempo change, hors des voix. Le titre affiché change quand le suivant prend la main. Le tout dure de 12 à 32 s, selon les titres.
  - Quand les tempos sont éloignés (de 8 à 15 %), seule la rencontre est possible : les deux titres changent de tempo ensemble, sur 24 ou 32 temps, jamais un titre tout seul. Le suivant retrouve son propre tempo juste avant de prendre la main. Sans rencontre possible, ou au-delà de 15 %, c'est AutoMix.
  - Une rencontre a son contrôle : kicks ensemble avant et après, une seule basse, une seule voix, notes communes, les deux titres entendus. Le moment commun doit être un sommet : au moins aussi fort que le plus fort des deux titres seul, avec en plus au moins une frappe de plus tous les 8 temps, ou 0,5 dB de plus au-dessus de 600 Hz, sans perdre plus d'une demi-frappe par temps ni 1,5 dB. L'énergie ne doit pas baisser de plus de 0,5 LU quand le suivant prend la main. Pour y arriver, le titre en cours est monté de 5 dB au plus et s'efface un instant sur les coups qui satureraient. Quand une rencontre est refusée, la suivante est choisie selon la raison. L'analyse garde les notes, le rythme et l'instant des attaques de chaque temps ; les analyses déjà faites sont refaites une fois.
  - Le long mélange fait jouer les deux titres ensemble pendant 48, 64 ou 80 temps avant le drop, sur le kick du titre en cours. La mélodie du suivant monte peu à peu pendant que l'autre s'efface. Une seule voix à la fois : celle du titre en cours revient en rappel, ou celle du suivant s'annonce avant son drop. Sans voix utilisable (l'Apple TV ne sait pas l'isoler), c'est la boucle la plus reconnaissable du titre en cours. Deux tonalités connues pour être éloignées sont écartées. Le contrôle compare ensuite les notes jouées par les deux titres et refuse un mélange où elles ne vont pas ensemble, ou bien où l'un des deux titres cache l'autre.
  - Le double drop accepte jusqu'à 6 % d'écart de tempo. Les deux montées s'entendent ensemble pendant 32 temps au moins, avec le même contrôle des notes, et un kick sur un quart de ces temps ; il reste rare. La montée du titre en cours est choisie de préférence avec 32 temps sans basse au plus.
  - Le contrôle entend aussi les clics, les coupes franches, un titre décalé d'un demi-temps et un kick à deux attaques. Deux kicks joués ensemble doivent pouvoir être comparés, sinon la transition est refusée ; un kick manquant compte comme un écart. Le drop ne peut pas être plus de 1,5 LU sous le niveau du titre en cours.
  - Les gros tampons audio sont rendus au système dès la fin de chaque étape. Une analyse faite sans détecteur de voix (refusé en arrière-plan) est refaite plus tard.
  - Un fichier au-delà de 96 kHz reste à AutoMix (trop de mémoire), comme un fichier abîmé dont la lecture s'arrête avant la fin : le titre aurait été raccourci sans prévenir. La place demandée sur le disque suit la fréquence du titre.
  - Si le système refuse d'isoler la voix, seule une phrase déjà sans musique est annoncée.
  - Quand aucune transition n'est possible et que les titres se suivent simplement, le blanc entre eux n'est plus allongé de 55 ms par ce mode.
  - Ce que le DJ coupe au début ou à la fin d'un titre ne compte pas comme un abandon dans les mix.
- **Bouton « Enchaîner ».** Il est à côté d'« Aléatoire » sur les playlists, les listes de titres, les playlists Deezer, les téléchargements, les mix du jour et « J'ai envie de… ». Les titres sont rangés par tempo (le double et la moitié comptent comme proches) et par énergie, en vague, sans saut brusque. Le tempo vient de Deezer quand il le donne, sinon des analyses de l'AutoMix. Il est gardé dans `track-tempo.json`.
- Les mix du jour tiennent aussi compte du tempo dans leur ordre.
- **Tempo mesuré par Echo.** Deezer ne donne presque jamais le BPM de la techno (3 titres sur 257 vérifiés). Echo mesure donc lui-même le tempo et l'énergie sur l'extrait de 30 s de Deezer, une seule fois par titre, en Wi-Fi seulement (environ 500 Ko). Un tempo lu aux deux tiers est corrigé (103 devient 155), et un tempo lu à la moitié compte comme le vrai.
  - Une nouveauté nettement plus lente que les titres écoutés en entier est écartée des mix, dans les mêmes cas que les titres trop doux.
  - L'ordre des mix et « Enchaîner » profitent de ces tempos.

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

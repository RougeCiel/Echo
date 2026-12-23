# Changelog

## Non publié

### Ajouts
- **La lecture survit à une fermeture.** La file, le titre en cours, la position, l'aléatoire et la radio sont gardés dans `playback-state.json`. Au lancement, Echo reprend en pause, sans réseau. Le premier appui sur Lecture repart au même endroit. La sauvegarde a lieu à chaque changement, toutes les 10 s pendant la lecture et au passage en arrière-plan.
- **Sets YouTube.** La recherche montre une étagère « Sets · YouTube » : vidéos de 20 min à 6 h, avec miniature, chaîne et nombre de vues. Un set se lit en flux HLS, audio seul. Il ne passe ni par les torrents, ni par la fabrication d'un fichier, ni par l'AutoMix. Il reste hors des mix, des goûts et des scrobbles.
- **Bouton « Enchaîner ».** Il est à côté d'« Aléatoire » sur les playlists, les listes de titres, les playlists Deezer, les téléchargements, les mix du jour et « J'ai envie de… ». Les titres sont rangés par tempo (le double et la moitié comptent comme proches) et par énergie, en vague, sans saut brusque. Le tempo vient de Deezer quand il le donne, sinon des analyses de l'AutoMix. Il est gardé dans `track-tempo.json`.
- Les mix du jour tiennent aussi compte du tempo dans leur ordre.

### Changements
- **Mix « Faits pour vous ».** Ils suivent maintenant ce qui est écouté dans Echo :
  - les likes, suivis et playlists importés pèsent moins quand les écoutes dans Echo augmentent ;
  - Favoris, Énergie et Détente écartent les titres seulement importés d'artistes jamais écoutés dans Echo ;
  - Énergie et Détente partent des sous-styles de l'auditeur (hard techno, schranz, acid…) plutôt que de radios d'humeur génériques ;
  - Découvertes reste dans les genres de l'auditeur, part de 8 artistes, limite chaque radio à 8 titres et pénalise les versions « sped up », « nightcore » et « slowed » ;
  - 2 morceaux de plus de 15 min au plus dans En boucle et Favoris.
- **AutoMix.** Le premier drop du titre suivant et la fin du dernier pic du titre en cours tombent sur le changement de basses, calés sur les mesures. Fini le silence après la transition et le titre suivant qui repart mou.

### Corrections
- La barre de volume marche avec une sortie Bluetooth sur iPad. Si le système refuse, Echo règle son propre niveau.

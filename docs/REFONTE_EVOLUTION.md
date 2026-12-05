# Refonte « Survie, évolution et métamorphose » : plan par étapes

Objectif : donner au joueur un but à court, moyen et long terme, et des raisons de recommencer une vie.
Règle : on étend ce qui existe, on ne remplace rien.

## 1. Ce qui existe déjà (base solide)

| Système | Où | État |
|---|---|---|
| Cycle de vie Œuf → Larve → Mue/Cocon → Adulte (holo/hémimétabole) | GrowthAndNestService, EvolutionDomain | ✅ |
| Niveaux 1-20 par vie, XP selon le mode de vie | ProgressionService, EvolutionDomain | ✅ |
| Traits de branche (niv. 5/10/15), castes sociales | EvolutionTraits | ✅ |
| PE persistants, série quotidienne, records de vie | ProgressionService | ✅ |
| 3 défis tournants + coffre / 5 défis | QuestService | ✅ |
| 12 quêtes de maîtrise (bonus permanents) | MasteryQuests | ✅ |
| Faim, soif, température, oxygène, hypothermie, surchauffe | SurvivalService | ✅ |
| 4 zones de saison, jour/nuit, pluie | SeasonZones, SeasonVisualService | ✅ |
| 5 animaux géants, insectes sauvages, carcasses | AnimalService, WildInsectService, CarcassService | ✅ |
| Nids, construction, creusement, maman PNJ/joueuse | Nest*, DigService, NpcMotherService | ✅ |

**Ce qui manquait le plus** : un but à long terme, de la découverte, des choix qui changent l'issue d'une vie et
de la rareté désirable. Les mutations n'étaient que des couleurs tirées au hasard.

## 2. Phases

### Phase 1 : génétique et découverte ✅ (livrée)
- **Raretés** (8 paliers : Commun → Unique), `src/shared/Genetics.luau`.
- **Formes adultes** (8, dont 1 secrète) décidées à l'âge adulte par la vie de larve menée : chasse, bouchées,
  travail, vitesse de croissance, zone de saison, nuit, pluie. Elles sont irréversibles pour la vie et donnent des bonus réels.
- **Mutations** (13) avec avantage ET inconvénient : 5 de pure chance, 8 **méritées** (condition de vie :
  Géant = gros mangeur, Givre = métamorphose en Hiver, Bioluminescent = de nuit, Spectre = secret...).
  Géant agrandit le corps ; Givre et Thermophile élargissent la plage de température (SurvivalService).
- **Variantes uniques** : forme et mutation précises, par exemple Robuste + Géant = Titan.
- **Codex** (touche J / bouton 📖) : espèces menées à l'âge adulte, formes, mutations, variantes. Ce qui est inconnu
  reste une silhouette noire avec « ??? », sa rareté et un indice. Chaque première découverte rapporte des PE selon la rareté.
- **Écran de mort** : il affiche un indice d'une découverte encore inconnue pour donner envie de rejouer.
- Tous les bonus passent par `EvolutionTraits.Totals` (agrégateur unique). Ils sont persistés dans le profil
  (union à la sauvegarde) et effacés à chaque nouvelle vie.

### Phase 2 : objectifs quotidiens et hebdomadaires ✅ (livrée)
- Livré : 3 objectifs quotidiens et 1 défi hebdomadaire, tirés de façon déterministe (joueur + période) dans
  `shared/Objectives.luau`, sauvegardés avec le profil et fusionnés proprement (`Objectives.Merge`). Récompenses :
  150 PE par objectif du jour, +300 PE si les 3 sont faits, 1500 PE pour l'hebdo. Affichage dans QuestTrackerView
  avec compte à rebours. Ils sont alimentés par `ActionHook`, enrichi des types Adulte, FormeRare, Mutation,
  Decouverte et RareFood.
- Reste à faire : missions secrètes révélées par le Codex, niveau de compte avec paliers.

### Phase 3 : monde dynamique à conséquences ✅ (livrée)
- `WorldEventService` déclenche un événement toutes les 7 à 11 min, tiré au hasard selon son poids, jamais deux en
  même temps. Le catalogue partagé est dans `shared/WorldEvents.luau`. L'état est répliqué par les attributs
  workspace `WorldEvent` et `WorldEventEndsAt`. Un bandeau dans QuestTrackerView affiche l'icône, un conseil et un
  compte à rebours.
- Effets **à découvert seulement** (un abri protège de tout), appliqués par SurvivalService :

  | Événement | Durée | Effets |
  |---|---|---|
  | ⛈️ Orage | 2 min | Déluge. À la fin, un nid sans personne de la famille à proximité perd 20 % de ses pièces (3 au plus). Les nids souterrains (Terre) et aquatiques sont épargnés. Ensuite, 6 champignons luminescents poussent. |
  | ☀️ Sécheresse | 3 min | Pluie coupée, +7 °C, soif ×1,8. |
  | ❄️ Gel | 2,5 min | -9 °C : hypothermie, vol bloqué. La mutation Givre protège. |
  | 🌪️ Vent violent | 2 min | Vitesse ×0,85 (×0,6 pour les volants), -2 °C. |
  | 🌑 Éclipse | 1,5 min | Nuit noire. Seule fenêtre pour la mutation secrète Éclipse. |

- Récompenses : 40 PE et une action « Evenement » pour chaque joueur vivant à la fin de l'événement. Objectifs
  associés : quotidien « Survivez à 1 événement », hebdomadaires « Survivez à 4 événements » et « Mangez 3
  champignons ».
- Mutations liées : Mycélienne (au moins 2 champignons dans la vie) et Éclipse (devenir adulte pendant une éclipse).
- Pour les tests : le bouton admin « 🌩️ Événement suivant » parcourt les cinq événements dans l'ordre.

### Phase 4 : prédateurs et boss ✅ (livrée)
- **Discrétion** (`shared/Stealth.luau`) : SurvivalService publie l'attribut joueur `Detectability`. La valeur de
  base vient de la mutation (Albinos, Dorée, Néon, Arc-en-ciel et Bioluminescent sont voyants ; Mélanique, Spectre
  et Éclipse sont discrets), de l'odeur de la nourriture transportée (×1,4) et du camouflage (×0,4). Les IA y
  ajoutent la nuit (×0,75, mais pas pour les prédateurs nocturnes) et l'abri (×0,5, WildInsectService seulement,
  car AnimalService ignorait déjà les joueurs abrités). Le résultat est borné entre 0,35 et 1,6, pour ne jamais
  aveugler les animaux géants. WildInsectService (`nearestPlayer`) et AnimalService (`findPrey`) divisent la
  distance par cette valeur, mise en cache au tick de présence. La barre de pouvoirs affiche l'état « 👁️ Discret »,
  « Normal » ou « Repérable ».
- **3 boss** (`shared/Bosses.luau`, simulés dans WildInsectService) : un corps géant (`ScaleTo`) avec son propre
  pool, une portée de morsure et une zone de touche agrandies, une vie ×14 à ×16, des dégâts ×2 à ×2,2, et un
  territoire fixe de 70 studs. Ils ne chassent pas, n'ont jamais peur, gardent toujours un corps, et reviennent
  sur leur territoire après 15 min. La faiblesse est appliquée par DamageService (×2 quand elle est active,
  ×0,6 sinon) :

  | Boss | Zone | Faiblesse |
  |---|---|---|
  | Reine Scolopendre | Automne | Le jour |
  | Mante Fantôme | Printemps | De dos |
  | Frelon Titan | Été | Pendant un orage ou un gel (événements de la phase 3) |

  Une alerte s'affiche à l'entrée du territoire (légende et indice). À la mort du boss, chaque joueur vivant
  dans un rayon de 90 studs gagne 600 à 800 PE, 200 XP, l'entrée Légendaire du Codex et l'action « Boss »
  (objectif hebdomadaire « Vainquez 1 boss »). La victoire est annoncée à tout le serveur. Le Codex a un onglet
  « 👑 Boss » : la légende et l'indice d'abord, la faiblesse une fois le boss vaincu.
- Pour les tests : le bouton admin « 👑 Aller au boss suivant ».

### Phase 5 : difficulté, hérédité, fin de jeu ✅ (livrée)
- **5 modes** (`shared/Difficulty.luau`) : Facile, Normal, Difficile, Extrême et Survie ultime. Le choix se fait
  dans le menu de spawn (remote `RequestSetDifficulty`, liste blanche, refusé pendant une vie) et le dernier mode
  est mémorisé dans le profil. Effets :
  - faim et soif ×0,7 à ×1,8 ;
  - dégâts des PNJ et du monde ×0,7 à ×1,9 (jamais le PvP) ;
  - détectabilité ×0,85 à ×1,3 ;
  - pas de soin au nid en Survie ultime ;
  - en échange, PE ×0,75 à ×2,2 et chance des mutations ×0,8 à ×3 (plafonnée à 90 %).
- **Hérédité** : un bébé né dans le nid d'une mère joueuse mutée reçoit `HeritageMutation`, posé à la naissance
  et effacé à chaque nouvelle vie. La chance de cette mutation est alors ×4, mais ses conditions restent exigées.
- **Niveau de compte** (`shared/AccountRank.luau`) : il est calculé à partir des PE cumulés (les PE ne sont jamais
  dépensés). La récompense quotidienne est créditée sans le multiplicateur de difficulté, car elle tombe dans le
  menu de spawn, où le mode se change librement. Chaque niveau donne +0,2 % d'XP, jusqu'à +10 %. Sept titres vont de « Œuf curieux » à « Mythe
  vivant ». Un toast s'affiche à chaque palier, et le niveau apparaît dans la barre de pouvoirs.
- **Fin de jeu** : compléter un onglet entier du Codex (espèces, formes, mutations, variantes, boss) débloque une
  collection, une seule fois (+1600 PE, annoncé à tout le serveur). Le compteur « 🏆 x/5 » est dans le titre du
  Codex.

### Ce qui reste possible (hors périmètre livré)
- Une perte à la mort qui grandirait avec la difficulté (aujourd'hui, tous les modes perdent la même chose : la
  forme adulte et la mutation). Les PE ne peuvent pas servir de pénalité, car la sauvegarde garde leur maximum.
- Les missions secrètes au sens strict (les formes, mutations et combos « Secret » en tiennent lieu).
- Des boss exceptionnels saisonniers, et des cosmétiques pour les titres de compte.

## 3. Réglages (phase 1)
- Seuils des formes : `Genetics.MORPHS` (`Check`). Chances et conditions des mutations : `InsectBodyPlans.Mutations`.
- La durée de vie est comptée depuis la naissance confirmée (choix d'espèce validé), pas depuis le menu.
- Auto-test hors Roblox : `luau tests/Genetics.selfcheck.luau`.

## 4. Points d'attention
- **Déploiement** : un serveur encore sur l'ancienne version effacerait les nouveaux champs du profil (formes,
  espèces, variantes, nouvelles mutations) à sa sauvegarde. Il faut publier avec « Migrer vers la dernière mise à jour » (fermer les anciens serveurs).
- Le HUD de température affiche encore la plage d'origine de l'espèce (le serveur et l'effet de givre appliquent bien Givre/Thermophile).

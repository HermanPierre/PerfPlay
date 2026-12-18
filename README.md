# PerfPlay

Lecteur Plex ultra fluide pour Freebox Player (Révolution / Delta). QML sur Qt 5, aucune animation,
lecture directe quand la box sait décoder, sinon transcodage par le serveur Plex.

> Projet indépendant, non affilié à Plex Inc. ni à Free.

## Installer (Mac)

```bash
brew install qt@5 ffmpeg node   # ffmpeg : vidéos du faux serveur Plex ; node : test des sous-titres
git clone --recursive https://github.com/HermanPierre/PerfPlay.git && cd PerfPlay
python3 tools/fbx.py setup
```

## Lancer sur le Mac

Avec un faux serveur Plex (films de test, aucun compte) :

```bash
python3 tools/fakeplex.py --port 32499 &
python3 tools/fbx.py local app -- --plex-tv=http://127.0.0.1:32499
```

Avec ton vrai compte Plex : `python3 tools/fbx.py local app` puis le code sur plex.tv/link.

Clavier : flèches, Entrée = OK, ⌫ = retour, M = menu, Espace = lecture/pause, Échap sur l'accueil = quitter.

## Lancer sur la Freebox

1. Sur le Player : Réglages > Système > Activer le mode développeur
2. `python3 tools/fbx.py run app` : l'app s'ouvre sur la télé, les logs s'affichent dans le terminal

## Publier sur le FreeStore

1. Remplacer `identifier` dans `app/manifest.json` par le préfixe de ton compte [FreeFactory](https://factory.free.fr/)
2. `python3 tools/fbx.py package app`, puis téléverser l'archive sur le FreeFactory

## Tests

```bash
python3 -m unittest tools/test_fbx.py tools/test_profile_access.py && for t in tools/test_*.js; do node $t || break; done
python3 tools/fakeplex.py &   # port 32400
/opt/homebrew/opt/qt@5/bin/qmltestrunner -import sdk/libfbxqml -import sdk/desktop -input tests/
```

## Contenu

| Chemin | Rôle |
| --- | --- |
| `app/` | L'app : `main.qml`, `PageStack.qml`, `plex/Plex.js` (API Plex), `pages/`, `components/` |
| `docs/architecture.md` | Contrat d'architecture et règles de performance |
| `docs/freebox-player.md`, `docs/plex-api.md` | Faits vérifiés sur la box et l'API Plex, avec sources |
| `tools/fbx.py` | Remplace le plugin QtCreator de Free (Windows/Linux seulement) : setup, local, discover, run, package |
| `tools/fakeplex.py` | Faux plex.tv + serveur Plex pour les tests |
| `sdk/libfbxqml`, `sdk/qmlapps_examples` | SDK et exemples de Free (sous-modules git) |

# Validation de LunaStore

## Résultats au 12 décembre 2026

### Signature sur l’iPhone

Le commit `5674ff5` a produit [l’IPA avec le moteur ARM64 intégré](https://github.com/LeVraiLunatix/LunaStore/actions/runs/49035185900). Son SHA-256 est `9773447dec63b6f24c52d8c88ae35bbe511a093ca0d3d106f42392702e1ffae9`. L’exécutable Mach-O fait 15 469 368 octets. Les contrôles portent sur l’architecture, la présence du moteur de signature, de RemotePairing et des traductions françaises dans l’archive. La compilation utilise le SDK iPhoneOS 26.5. Le test Rust appelle le moteur sans réseau pour vérifier le refus d’une clé de jumelage invalide. Les six tests Windows passent avec cette IPA, dont le contrôle de la copie de renouvellement dans les ressources signées en mode ad hoc.

Il reste à valider sur matériel la chaîne complète. Dans un premier temps, installer LunaStore depuis Windows et transmettre le jumelage USB. Sur l’iPhone, utiliser LocalDevVPN, vérifier l’identité retournée par Lockdown et se connecter avec le même compte. Débrancher le câble et arrêter le PC. Installer une petite IPA de test dont on possède le code, la lancer, la renouveler puis confronter le reçu au nouveau profil. Vérifier également le refus du mauvais fichier de jumelage, l’absence du VPN, l’expiration de session et la relance de LunaStore après son propre remplacement. Aucun de ces essais physiques ne peut être déduit du succès de la compilation.

### Version précédente avec compagnon Windows

Le commit `e9c439e` a produit [l’IPA avec jumelage Windows](https://github.com/LeVraiLunatix/LunaStore/actions/runs/49032162564). SHA-256 `4229940e3a0ab8678968e6941908f6e52452ecc6ad4849818b7341d70e1bb0a5`. Sur PC, les six tests spécifiques au compagnon Windows ont réussi. Ils couvrent le serveur HTTPS sur boucle locale, DPAPI, les noms de fichiers, la substitution d’IPA, le rejet d’un binaire invalide et la signature ad hoc d’une copie ARM64 par le moteur Rust. Le diagnostic de l’exécutable vérifie l’empreinte de l’IPA intégrée, le QR et DPAPI. Aucun compte Apple utilisé, aucun iPhone détecté pendant cette vérification.

### Version précédente et captures

Le commit `aded510` a produit [l’IPA](https://github.com/LeVraiLunatix/LunaStore/actions/runs/49014542697) et [les huit captures](https://github.com/LeVraiLunatix/LunaStore/actions/runs/49014542593). Les deux horodatages du catalogue ont été contrôlés après relance du simulateur. L’empreinte SHA-256 de LunaStore.ipa est `d2c3712804ec6abf22d31fa387fc319a5f08477acfde12e554492d2fa0fb4214`.

| Contrôle | Résultat et portée |
|---|---|
| Swift 6.2.3 sous Ubuntu/WSL | 7 tests XCTest réussis, dont lecture des deux dépôts publics et des IPA téléchargés. |
| Python 3.11 sous Windows | 7 tests réussis, dont requêtes HTTPS réelles sur boucle locale avec certificat temporaire. |
| Compilation GitHub Actions | Xcode 26.6, SDK iPhoneOS 26.5, minimum iOS 26.0. Archive IPA vérifiée avec exécutable Mach-O ARM64, ressources françaises et anglaises et sans profil de signature. Cible Seed compilée sans signature. |
| Tests GitHub Actions | 7 tests du compagnon et 6 tests Swift réussis. Le 7ᵉ test Swift de lecture des IPA publics a été ignoré en CI faute de téléchargements locaux. Il a réussi sous WSL. |
| Simulation | Lancement sur iPhone 17 Pro simulé, cinq onglets en français, écran d’accueil, modes clair et sombre. Mes apps et Activité sont vides en l’absence d’installations. |
| Ressources Xcode | Décodage OpenStep des deux projets, contrôle des références de fichiers, des cibles des schémas XML, des catalogues JSON et du plist. Icône opaque de 1024 px contrôlée visuellement. |
| Installation physique | Non exécutée. La signature avec un compte Apple, le jumelage et le renouvellement réel demandent un ordinateur configuré et un iPhone physique. |

Les tests Swift couvrent aussi le format classique, des URL ou empreintes invalides, le format du code de jumelage, les délais de renouvellement et le refus des reçus incohérents. Les tests du compagnon couvrent traversée de répertoire, liens symboliques, collisions, lecture d’extensions, contrôle de l’équipe, remplacement de LunaStore, transport, intégrité, exclusion mutuelle, annulation et refus de déclarer une installation réussie après échec. Les appels aux utilitaires Apple sont remplacés dans les tests. La réécriture du plist et le reconditionnement de l’archive utilisent les vrais fichiers de test.

## Reproduire sur macOS

Pour générer les captures, utilisez un Mac Apple Silicon équipé de Xcode 26 et d’au moins un simulateur iPhone iOS 26. La commande `bash Tools/screenshots.sh` place les PNG dans build/Screenshots. Le script démarre et configure un simulateur disponible et y lance l’app en français. Préférez un simulateur dédié aux tests. La sélection du premier onglet par la variable LUNA_TAB est compilée uniquement pour le simulateur.

Avec Python 3.11+, Swift 6 et OpenSSL 3 sur le PATH, depuis la racine du dépôt, exécutez les commandes suivantes.

```bash
python3 -B -m unittest discover -s Companion -v
swift test
```

Le test des publications est ignoré lorsque la variable LUNA_FIXTURES est absente. Pour le lancer, les commandes suivantes téléchargent les catalogues et IPA dans un dossier temporaire. Elles n’exécutent et n’installent aucun des logiciels téléchargés.

```bash
export LUNA_FIXTURES="$(mktemp -d)"
python3 Tools/check_sources.py "$LUNA_FIXTURES"
swift test
```

La commande de compilation locale sans identité de signature est `bash Tools/build-ipa.sh`. Le résultat attendu est build/LunaStore.ipa. Le script se termine en erreur si une commande échoue. Pour vérifier séparément la cible utilitaire, lancez la compilation suivante.

```bash
xcodebuild -project Companion/Seed.xcodeproj -scheme Seed -configuration Debug \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## Essais sur iPhone avant utilisation quotidienne

1. **Démarrage** — Initialisez une base neuve. Vérifiez le parcours guidé et son passage en mode catalogue. Testez anglais, français, modes clair et sombre, la plus grande taille de texte, VoiceOver et Réduire les animations. Contrôlez les barres de progression et les boutons de chaque écran.
2. **Sources** — Ajoutez un flux valide, un JSON invalide, un doublon et une URL HTTP. Vérifiez le maintien du cache après une panne. Supprimez une source, relancez l’app et vérifiez qu’elle ne revient pas.
3. **Jumelage** — Commencez en USB avec votre propre matériel. Vérifiez qu’un code corrompu ou une empreinte incorrecte échoue sans remplacer le jumelage enregistré. Coupez le réseau. Confirmez que le diagnostic VPN ne marque pas le Mac comme disponible.
4. **Signature réelle** — Utilisez d’abord une petite app de test que vous contrôlez. Annulez une première revue et vérifiez l’absence d’installation. Recommencez et confirmez. Comparez le reçu, le bundle installé dans Xcode, l’équipe, le certificat et la date du profil. Vérifiez le lancement. Répétez avec une extension et un framework embarqué.
5. **Renouvellement** — Enregistrez une donnée de test dans l’app, renouvelez-la et contrôlez que l’identité et les données persistent. Vérifiez la date réellement retournée même si elle n’avance pas. Changez la configuration des droits et vérifiez le refus du renouvellement sans revue. Testez la mise à jour par la source d’origine.
6. **Interruption** — Interrompez le réseau après envoi puis rétablissez-le. L’entrée doit rester non confirmée jusqu’à obtention du reçu. Testez le refus d’installation par iOS, les quotas, l’absence du Mac, la reprise après relance et la file de plusieurs IPA. Testez le remplacement de LunaStore en dernier, avec un accès Xcode disponible.
7. **Arrière-plan** — Autorisez les notifications et l’actualisation en arrière-plan. Contrôlez les requêtes en attente, l’annulation de la tâche par iOS et le retour au premier plan. La planification est opportuniste. Vérifiez aussi l’export du journal pour confirmer qu’aucun identifiant, secret ou nom d’application ne figure dans le fichier.

## Protocole privé du compagnon

Le code associe l’URL HTTPS locale, l’empreinte SHA-256 du certificat DER et un secret aléatoire de 32 octets, séparés par des barres verticales. Les requêtes utilisent un jeton Bearer. Le service traite un seul IPA à la fois.

| Route | Effet |
|---|---|
| GET /status | Interroge l’iPhone USB et les certificats du portail sous Windows, ou CoreDevice et les identités locales sur Mac. Ne prouve pas qu’Apple accordera le prochain profil. |
| POST /review | Reçoit les octets et X-SHA256, vérifie le hachage, extrait sous garde et prépare une revue valable dix minutes. |
| DELETE /jobs/{id} | Libère une revue encore en attente. Aucun retour arrière après le lancement de la signature. |
| POST /jobs/{id} | Engage une seule fois la demande associée. Un appel répété renvoie son état. |
| GET /jobs/{id} | Fournit la phase, l’erreur technique filtrée ou le reçu. Les résultats restent en mémoire pendant 24 heures au maximum. |

Sous Windows, la confirmation implique le succès du transfert et de l’installation, puis la correspondance de l’identifiant et du numéro de build dans Installation Proxy. Sur Mac, les réponses positives à l’installation exigent à la fois le succès de la commande et la présence de l’identifiant final dans installedApplications. Le client valide aussi le numéro de travail, le hachage de l’IPA, le plan lié à l’équipe et à l’appareil, la liste des profils et leur validité.

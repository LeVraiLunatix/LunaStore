# Validation de LunaStore

## Résultats au 12 décembre 2026

| Contrôle | Résultat et portée |
|---|---|
| Swift 6.2.3 sous Ubuntu/WSL | 7 tests XCTest réussis, dont lecture des deux dépôts publics et des IPA téléchargés. |
| Python 3.11 sous Windows | 7 tests réussis, dont requêtes HTTPS réelles sur boucle locale avec certificat temporaire. |
| App SwiftUI | Analyse syntaxique Swift de tous les fichiers réussie. Les API SwiftUI, SwiftData, Keychain, BackgroundTasks et Network exigent le SDK Apple pour leur compilation. |
| Ressources Xcode | Décodage OpenStep des deux projets, contrôle des références de fichiers, des cibles des schémas XML, des catalogues JSON et du plist. 156 clés de localisation communes. Icône opaque de 1024 px contrôlée visuellement. |
| Installation physique | Non exécutée. Aucun Xcode, certificat Apple, Mac jumelé ni iPhone fourni à la session. Le workflow macOS est livré sans exécution distante. |

Les tests Swift couvrent aussi le format classique, des URL ou empreintes invalides, le format du code de jumelage, les délais de renouvellement et le refus des reçus incohérents. Les tests du compagnon couvrent traversée de répertoire, liens symboliques, collisions, lecture d’extensions, contrôle de l’équipe, remplacement de LunaStore, transport, intégrité, exclusion mutuelle, annulation et refus de déclarer une installation réussie après échec. Les appels aux utilitaires Apple sont remplacés dans les tests. La réécriture du plist et le reconditionnement de l’archive utilisent les vrais fichiers de test.

## Reproduire sur macOS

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
| GET /status | Interroge CoreDevice et les identités de signature locales. Ne prouve pas qu’Apple accordera le prochain profil. |
| POST /review | Reçoit les octets et X-SHA256, vérifie le hachage, extrait sous garde et prépare une revue valable dix minutes. |
| DELETE /jobs/{id} | Libère une revue encore en attente. Aucun retour arrière après le lancement de la signature. |
| POST /jobs/{id} | Engage une seule fois la demande associée. Un appel répété renvoie son état. |
| GET /jobs/{id} | Fournit la phase, l’erreur technique filtrée ou le reçu. Les résultats restent en mémoire pendant 24 heures au maximum. |

Les réponses positives à l’installation exigent à la fois le succès de la commande et la présence de l’identifiant final dans installedApplications. Le client valide aussi le numéro de travail, le hachage de l’IPA, le plan lié à l’équipe et à l’appareil, la liste des profils et leur validité.

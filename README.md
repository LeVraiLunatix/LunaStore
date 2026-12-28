# LunaStore

Application SwiftUI en français et en anglais, pour iPhone ARM64 sous iOS 26. Le catalogue fonctionne sur l’iPhone. Le mode expérimental **Signer sur l’iPhone** permet de préparer et signer les apps sur l’iPhone après le jumelage initial sous Windows. La signature par ordinateur reste proposée en option.

## Démarrer avec Windows sans Mac personnel

Ouvrez **Appareils Apple**, branchez l’iPhone, confirmez la confiance puis lancez **LunaStore-Companion.exe**. L’IPA est intégrée. Sélectionnez votre équipe, cliquez sur **Installer ou renouveler LunaStore**, ouvrez l’app, puis cliquez sur **Préparer l’iPhone**. Gardez le Wi-Fi activé, ouvrez **Réglages › Compte et jumelage**, vérifiez le jumelage USB puis connectez votre compte sur l’iPhone. Aucun VPN n’est nécessaire (liaison directe, iOS 26.4 et plus, pas encore validée sur tous les appareils). Le mode local n’utilise pas le QR code. Une fois le jumelage confirmé, le PC peut être éteint. Consultez le [guide Windows](Docs/Windows.md) pour les prérequis, le service tiers Anisette, le dépannage et la compilation. Le compagnon Windows est expérimental.

**État de validation** — La cible ARM64 et le compagnon Seed compilent sur GitHub Actions avec Xcode 26.6. L’interface a été lancée sur le simulateur iPhone 17 Pro. La signature de développement et l’installation sur iPhone physique restent à vérifier. [Analyse des références et limites](Docs/Faisabilite.md) · [Résultats et plan de validation](Docs/Validation.md).

## Récupérer la compilation et les captures

Sur GitHub, ouvrez [Actions › iOS](https://github.com/LeVraiLunatix/LunaStore/actions/workflows/ios.yml), choisissez la dernière exécution réussie et téléchargez l’artefact **LunaStore-unsigned**. Décompressez l’archive pour obtenir LunaStore.ipa. Ce fichier doit être signé et provisionné pour votre appareil. Avec Windows, utilisez le [guide dédié](Docs/Windows.md). Les lancements manuels du workflow iOS incluent aussi la construction de l’artefact **LunaStore-Windows**.

Le workflow indépendant [iPhone screenshots](https://github.com/LeVraiLunatix/LunaStore/actions/workflows/screenshots.yml) produit l’artefact **LunaStore-iPhone**. Utilisez Run workflow pour régénérer les huit captures depuis la branche choisie. Pour comparer une compilation et ses captures, vérifiez que les deux exécutions utilisent le même commit. Le simulateur consulte les sources publiques, dont le contenu peut évoluer.

## 1. Option Mac avec Xcode

1. Sur un Mac compatible, installez Xcode 26, le SDK iOS 26 et Python 3.11 ou ultérieur. Ouvrez Xcode une première fois pour installer ses composants. Vérifiez avec `xcodebuild -version`, `xcrun --sdk iphoneos --show-sdk-version`, `python3 --version` et `openssl version`. Si nécessaire, sélectionnez cette version de Xcode dans Settings › Locations › Command Line Tools.
2. Connectez-vous dans Xcode › Settings › Accounts. Effectuez la double authentification chez Apple. Notez votre équipe et son Team ID à dix caractères. Dans Manage Certificates, vérifiez que le Mac possède une identité Apple Development avec sa clé privée. Xcode peut en créer une. Ne révoquez aucun certificat utilisé ailleurs.
3. Branchez l’iPhone en USB, déverrouillez-le et acceptez « Faire confiance ». Dans Réglages › Confidentialité et sécurité, activez le mode développeur si demandé puis redémarrez. Attendez la fin de la préparation de l’appareil dans Xcode › Window › Devices and Simulators.
4. Ouvrez **LunaStore.xcodeproj**. Le fichier Package.swift à la racine sert aux tests du cœur. Laissez SwiftPM récupérer [ZIPFoundation 0.9.20](https://github.com/weichsel/ZIPFoundation/releases/tag/0.9.20) sous [licence MIT](Docs/ZIPFoundation.txt).
5. Dans la cible LunaStore › Signing & Capabilities, choisissez votre équipe, laissez la signature automatique et saisissez un identifiant unique terminé par `.lunastore`. Par exemple, pour le préfixe personnel fictif `fr.exemple.prenom`, utilisez `fr.exemple.prenom.lunastore`. Conservez ce préfixe pour le compagnon.
6. Sélectionnez votre iPhone et lancez Product › Run. Si iOS le demande, approuvez le développeur dans Réglages › Général › VPN et gestion de l’appareil. Ouvrez LunaStore. La découverte peut être utilisée sans jumelage Mac.

## 2. Jumeler le compagnon Mac

Depuis le dossier LunaStore sur le Mac, sur un réseau privé de confiance, lancez la commande suivante.

```bash
python3 Companion/setup_mac.py
```

Sélectionnez le bon iPhone. Entrez le Team ID puis le préfixe personnel sans `.lunastore`. Le script utilise le nom Bonjour du Mac, interroge CoreDevice et génère un certificat local et un jeton. Gardez ce terminal privé et ouvert. Autorisez Python dans le pare-feu local si nécessaire. Pour une configuration directe, renseignez TEAM_ID, IPHONE_UDID et NAMESPACE dans votre shell. L’UDID matériel est l’Identifier de l’iPhone dans Xcode.

```bash
python3 Companion/server.py --host "$(scutil --get LocalHostName).local" \
  --team "$TEAM_ID" --device "$IPHONE_UDID" --namespace "$NAMESPACE"
```

Sur l’iPhone, ouvrez Réglages › Compte Apple et ordinateur. Collez le code entier affiché par votre Mac dans le champ sécurisé, puis touchez **Vérifier et enregistrer**. Autorisez le réseau local. Comparez l’équipe et les six derniers caractères de l’identifiant avec ceux du Mac. Le code est conservé dans le trousseau, limité à cet appareil, accessible après le premier déverrouillage. Ne le partagez avec personne. Le code donne accès à la signature et à l’installation sur cet iPhone.

Le jumelage USB de confiance est géré par macOS. Le code HTTPS relie LunaStore au compagnon. L’iPhone communique avec le Mac sur le réseau local même lorsqu’il est branché. Commencez en USB. Pour essayer sans câble, configurez la connexion réseau de l’appareil dans Xcode et vérifiez que `xcrun devicectl device info details --device "$IPHONE_UDID"` fonctionne après débranchement.

## 3. Installer et renouveler en mode ordinateur

- Dans **Sources**, contrôlez l’éditeur et l’URL. Les flux Sona, Drivecord et Somna sont chargés au premier démarrage après l’accueil. Les sources personnalisées doivent utiliser HTTPS. Tirez pour synchroniser ou utilisez le bouton individuel. Le dernier catalogue lisible est conservé en cas de panne. Balayez une source vers la gauche pour la retirer.
- Dans **Découvrir**, choisissez Obtenir. Pour une archive locale, choisissez **Mes apps › Importer un IPA**. Sélectionnez exclusivement des logiciels dont vous avez le droit d’installer et de signer une copie. Le fichier est copié, haché et inspecté, puis envoyé à l’ordinateur jumelé pour analyse et extraction.
- Vérifiez la provenance, la version, les droits, l’équipe, l’appareil et les nouveaux App IDs. Sans empreinte publiée, le SHA-256 lie les deux copies et ne prouve pas l’identité de l’auteur. Une source malveillante peut publier elle-même une empreinte valide. Une app existante avec le même identifiant signé peut être remplacée. Faites une sauvegarde.
- Sous Windows, le moteur Rust demande les profils, signe et vérifie l’installation via USB. Sur Mac, après accord, Xcode prépare des profils de développement, codesign signe les composants de l’intérieur vers l’extérieur et vérifie le résultat. Le compagnon reconstruit Signed.ipa temporairement et soumet le paquet .app à devicectl. Seul un résultat positif comportant le bon identifiant produit une entrée dans **Mes apps**. Les barres chiffrées suivent les octets transférés. Les commandes sans mesure fiable affichent une activité indéterminée.
- **Renouveler** réutilise la même archive, le même appareil et le même plan de signature. Une mise à jour nécessite une nouvelle validation. **Tout renouveler** traite les apps en série. L’échéance retenue est celle du premier profil à expirer. Xcode peut réutiliser un profil encore valide. Une réinstallation réussie ne garantit donc pas sept jours supplémentaires.
- Dans **Réglages**, activez les rappels et le renouvellement si souhaité. La fenêtre de tentative commence 48 h avant l’échéance. Une nouvelle tentative est demandée après une heure en cas d’échec. iOS garde la décision de lancer et de suspendre la tâche. Le compagnon et la session Apple doivent rester actifs. Windows exige un câble USB. Pour les gros IPA, privilégiez le premier plan.
- En cas d’interruption, ouvrez **Activité › Vérifier le résultat**. Le compagnon garde les reçus 24 h en mémoire, jusqu’à son arrêt au plus tard. Une demande de validation non confirmée expire après 10 min. Si le reçu est perdu, contrôlez d’abord l’iPhone avant d’oublier le résultat attendu. Le retrait du suivi ne désinstalle rien. Utilisez l’écran d’accueil pour supprimer une app, puis effacez les IPA inutilisés dans Réglages.

## 4. Capacités, limites et auto-renouvellement sur Mac

Le compagnon construit uniquement la cible locale Companion/Seed.xcodeproj. Il n’exécute aucun projet provenant de l’IPA. Pour chaque bundle, l’identifiant devient `NAMESPACE.apps.ID_ORIGINAL`. Préservez la même équipe et le même préfixe pour conserver l’identité de l’app. Changer d’identité, de trousseau ou de groupe partagé peut rendre des données inaccessibles. Les extensions nécessitent leurs propres App IDs.

Par défaut, les entitlements réellement signés sont ceux du petit paquet généré par Xcode. Pour demander des capacités supplémentaires, lancez le compagnon avec `--capabilities` suivi du chemin d’un répertoire privé de votre Mac. Placez-y un fichier plist dictionnaire par **identifiant final**, nommé `IDENTIFIANT_FINAL.plist`. N’y placez que des capacités autorisées pour votre équipe et contrôlées par vous. Les clés d’identité, de trousseau et de débogage sont réservées. Les clés supplémentaires sont affichées avant accord. Les valeurs sont liées à l’approbation par une empreinte. Les groupes d’apps, iCloud, notifications push, domaines associés et extensions complexes peuvent exiger des modifications dans le projet d’origine. Les droits d’une signature tierce ne sont pas repris automatiquement.

Les IPA chiffrés ou protégés par DRM, les apps imbriquées comme les apps Watch, les liens symboliques, les ZIP chiffrés et les architectures non compatibles ne sont pas pris en charge. Limites de 1 Gio compressé, 3 Gio décompressés, 50 000 entrées et 12 bundles signables. Prévoyez plusieurs Gio libres sur le Mac. Les catalogues classiques AltStore en versions multiples et anciennes entrées simples sont traités. Les flux nécessitant Patreon, une session privée ou une distribution marketplace ne sont pas pris en charge.

Pour renouveler LunaStore elle-même, utilisez une archive de votre propre build avec **exactement** le même identifiant et la même équipe que l’installation Xcode. À la racine du projet, en donnant à NAMESPACE la même valeur que précédemment, exécutez les commandes suivantes.

```bash
bash Tools/build-ipa.sh "${NAMESPACE}.lunastore"
python3 Companion/setup_mac.py --self-ipa build/LunaStore.ipa
```

Transférez l’IPA inchangé vers Fichiers et importez-le dans LunaStore. Le compagnon réserve cet identifiant et exige l’empreinte de l’archive locale explicitement choisie. Au remplacement, iOS peut arrêter LunaStore. Relancez-la pendant que le compagnon est actif pour récupérer le reçu. Gardez l’option `--self-ipa` à chaque démarrage du compagnon pour les renouvellements. Ce flux reste expérimental. Si LunaStore est expirée, utilisez Xcode pour la relancer avec la même identité.

## 5. Sécurité et diagnostic

Le serveur est personnel. N’ouvrez pas son port 8743 sur Internet. Aucun mot de passe Apple ne transite par LunaStore. Le transport vérifie le certificat du Mac par empreinte SHA-256 et refuse les redirections du compagnon. Les certificats HTTPS et le jeton du service restent dans `~/.lunastore/` sur le Mac, avec accès limité au compte local. Arrêtez le service avec Ctrl+C hors utilisation. En cas de fuite, arrêtez-le, déplacez le fichier .token concerné dans un emplacement protégé, redémarrez et jumelez à nouveau. Pour renouveler le certificat après 180 jours, déplacez aussi server.key et server.pem ensemble, puis recommencez le jumelage. Oublier le Mac efface le code de l’iPhone uniquement.

| Symptôme | Vérification |
|---|---|
| Mac introuvable | Même réseau privé, Bonjour .local, pare-feu, Réglages › Confidentialité et sécurité › Réseau local. Le VPN est facultatif. |
| Erreur TLS ou HTTP 401 | Heure des appareils, nom du Mac, validité du certificat et nouveau code issu de votre propre terminal. |
| HTTP 409 | Le Mac traite une autre archive. Terminez ou annulez sa vérification. |
| Erreur xcodebuild | Vérifiez l’équipe, le compte, les capacités et les quotas. Ouvrez Seed.xcodeproj pour reproduire une compilation avec le même identifiant final. |
| Erreur devicectl | Vérifiez le câble, le mode développeur, l’UDID, la confiance et l’espace disponible. |
| VPN accessible mais installation impossible | Le test TCP 10.7.0.1:49152 ne valide pas RemotePairing. Le compagnon Windows ou Mac reste nécessaire. |

Les journaux exportés contiennent l’heure, l’action, les étapes et le résultat. N’y figurent ni jetons, ni noms d’apps, ni identifiants, ni URLs. La bibliothèque décrit le dernier état confirmé. Une suppression manuelle, une révocation ou une restauration externe peuvent rendre cet état obsolète. Il n’y a pas de désactivation avec sauvegarde automatique.

## 6. Développement

Le projet Xcode et les schémas sont livrés. Les fichiers Swift du cœur sont partagés avec le paquet de tests. `python3 Tools/projects.py` régénère les projets et le plist après une modification de la liste des fichiers. Cette opération remplace les réglages Xcode locaux. Conservez votre équipe et vos identifiants à part. Le workflow [iOS](.github/workflows/ios.yml) compile sans signature et conserve l’IPA en artefact. Aucun secret Apple n’est requis pour cette compilation. Le guide de validation décrit les tests et les étapes manuelles restantes.

## Licence

LunaStore est publié sous licence [AGPL-3.0](LICENSE). Il intègre [LiveContainer](https://github.com/LiveContainer/LiveContainer) 3.8.0 (AGPL-3.0), en sous-module dans `ThirdParty/`. Les modifications apportées à LiveContainer sont appliquées à la compilation par `Tools/livecontainer.py`.

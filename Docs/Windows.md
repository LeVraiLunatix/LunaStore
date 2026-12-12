# LunaStore sur Windows

Cette version expérimentale utilise un PC Windows x64, un câble USB de données et un iPhone ARM64 sous iOS 26. Aucun Mac personnel, Xcode, VPN ou abonnement à un service de signature n’est nécessaire. GitHub Actions compile l’app iOS sur une machine macOS distante. La signature pour l’iPhone s’effectue sur le PC. Sans ordinateur, le catalogue reste consultable.

## Première installation

1. Ouvrez **Appareils Apple** sur le PC. Branchez et déverrouillez l’iPhone, confirmez **Faire confiance** sur l’iPhone et vérifiez qu’il apparaît sur le PC. Utilisez un réseau privé de confiance avec accès à Internet.
2. Lancez **LunaStore-Companion.exe**. Le fichier contient l’IPA. Windows peut indiquer un éditeur inconnu car l’exécutable ne porte pas de signature Authenticode. Vérifiez la provenance et l’empreinte de l’exécutable. Aucun droit administrateur n’est demandé par le compagnon.
3. Cliquez sur **Détecter**, vérifiez les six derniers caractères de l’identifiant et choisissez **Connexion**. Lisez la notice Anisette. Saisissez les informations Apple et le second facteur dans la fenêtre locale uniquement. Si aucune équipe n’apparaît, vérifiez les accords sur [le portail Apple](https://developer.apple.com/account/).
4. Sélectionnez votre équipe, puis **Installer ou renouveler LunaStore**. Confirmez le bon iPhone. Cette opération peut enregistrer l’appareil, demander un certificat de développement et utiliser un App ID. Aucune révocation automatique. Le compagnon vérifie ensuite l’identifiant et la version sur l’iPhone.
5. Si iOS le demande, activez **Réglages › Confidentialité et sécurité › Mode développeur**, redémarrez et confirmez. Si nécessaire, approuvez le développeur dans **Réglages › Général › VPN et gestion de l’appareil**. Ouvrez LunaStore.

## Jumeler et renouveler

- Sur le PC, sélectionnez l’adresse IPv4 du réseau partagé avec l’iPhone. Cliquez sur **Afficher le QR code**. Si le pare-feu demande un accès, limitez-le au réseau privé de confiance. Aucune redirection de port sur la box.
- Sur l’iPhone, ouvrez **LunaStore › Réglages › Compte Apple et ordinateur › Scanner le QR code**. Autorisez la caméra et le réseau local. Vérifiez l’adresse, puis touchez **Vérifier et enregistrer**. Le code texte complet sous le QR est une autre possibilité. Contrôlez l’équipe et l’iPhone.
- Pour installer une autre app, utilisez **Découvrir** ou **Mes apps › Importer un IPA**. Réservez cette opération aux apps de provenance sûre que vous êtes autorisé à signer. Contrôlez le résumé avant d’accepter. La communication avec le PC passe par HTTPS sur le réseau local. La communication du PC avec iOS passe par USB, câble branché.
- Gardez la session Windows ouverte, le PC éveillé et l’iPhone connecté pour les installations et les renouvellements. Après avoir fermé le compagnon, reconnectez-vous avec la même équipe et relancez le partage via **Afficher le QR code**. Un nouveau scan est nécessaire en cas de changement d’adresse, de certificat, d’équipe ou de révocation.
- Pour renouveler LunaStore elle-même, utilisez **Installer ou renouveler LunaStore** avec la même équipe, y compris si l’app ne démarre plus. L’installation initiale depuis le PC ne crée pas de ligne dans **Mes apps**. Pour demander un renouvellement depuis l’iPhone, importez le fichier LunaStore.ipa strictement identique à la copie intégrée. iOS peut arrêter LunaStore pendant son remplacement. Utilisez **Activité** après relance. La planification iOS et la prolongation effective du profil ne sont jamais garanties.

## Confidentialité et limites

L’authentification Apple passe par [isideload](https://github.com/nab138/isideload) et des interfaces non officielles susceptibles de changer. Avec votre accord, le fournisseur Anisette tiers `ani.iloader.app` traite les données techniques nécessaires à cette authentification. Ne communiquez ni mot de passe ni code de vérification dans une conversation, un ticket ou une capture. Le mot de passe n’est pas écrit sur disque par le compagnon. Fermer le programme arrête la session en mémoire. Les informations Anisette et l’identité de développement persistent dans le Gestionnaire d’identifiants Windows. Supprimer l’identité peut rendre un certificat inutilisable.

Le QR donne le droit de demander une installation sur l’appareil sélectionné. Ne le partagez pas. **Arrêter le partage** ferme le serveur. **Révoquer ce jumelage** invalide le code de ce couple appareil, équipe et adresse. La clé TLS et le jeton sont chiffrés avec DPAPI dans `%LOCALAPPDATA%\LunaStore`. Le serveur écoute l’adresse sélectionnée sur le port TCP 8743. L’app vérifie l’empreinte du certificat et utilise son trousseau.

Sous Windows, le préfixe est `ls.<équipe en minuscules>.` suivi de l’identifiant d’origine. Conservez la même équipe et faites une sauvegarde avant de remplacer une app. Une installation Xcode sous un autre identifiant n’est pas migrée. La signature limite les droits à ceux d’une app de développement de base. Les noms des droits XML d’origine sont affichés à titre indicatif. Groupes partagés, iCloud, notifications push et autres capacités particulières peuvent manquer. Pas d’app chiffrée, d’app Watch imbriquée ni d’extension imbriquée. Les quotas, le second facteur, les certificats et les profils dépendent d’Apple. L’authentification réelle et l’installation physique restent à tester.

## Recompiler sans Mac personnel

Pour un utilisateur de l’exécutable, cette section est facultative. Pour les développeurs, lancer **Actions › iOS › Run workflow** dans le dépôt. Le job macOS compile l’IPA sans secret de signature. Le job Windows des lancements manuels incorpore cette IPA dans le compagnon et exécute les tests. Les identifiants Apple ne doivent jamais être fournis à GitHub.

En local, récupérer l’artefact **LunaStore-unsigned**, placer son fichier dans `build/LunaStore.ipa` et utiliser Python 3.11 x64 avec Tcl/Tk, Rust stable MSVC, les outils de build Visual Studio pour C++ et le SDK Windows. Depuis la racine du dépôt sous PowerShell, exécuter `./Companion/build_windows.ps1`. Les fichiers se trouvent dans `build/Windows`. Le diagnostic intégré ne se connecte pas à Apple.

Le transport USB utilise [idevice](https://github.com/jkcoxson/idevice). La signature utilise [apple-codesign-quick](https://github.com/Dadoum/apple-crates) 0.1.0 sous [LGPL 2.1 ou ultérieure](LGPL-2.1.txt). Les sources de cette bibliothèque, du moteur et les notices sont dans Licences-et-sources.zip. Pour modifier et rééditer les liens, placer la bibliothèque à côté de Companion, ajouter `[patch.crates-io]` puis `apple-codesign-quick = { path = "../../apple-codesign-quick-0.1.0" }` à Companion/windows/Cargo.toml. Régénérer le verrou avec `cargo update --manifest-path Companion/windows/Cargo.toml -p apple-codesign-quick`, puis relancer le script dans le dépôt.

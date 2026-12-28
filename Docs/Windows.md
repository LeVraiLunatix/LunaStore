# LunaStore sur Windows

Le mode **Signer sur l’iPhone** est expérimental. Il embarque le moteur de signature et d’installation dans LunaStore. Seule la mise en route nécessite un PC Windows x64, un câble USB de données et un iPhone ARM64 sous iOS 26. Les installations suivantes utilisent le Wi-Fi (ou le partage de connexion), sans VPN. Pas de deuxième store à installer. L’IPA est compilée sur GitHub Actions. Les essais sur appareil physique restent à faire.

La liaison directe suit la technique publiée par [ldprobe](https://github.com/zhosix/ldprobe) : l’app joint son propre iPhone par l’interface de boucle, avec le jumelage classique transmis par le PC. En cas d’échec, `tmp/LunaDirect.txt` (dossier de l’app, sans aucune clé) garde la trace. [LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN), retiré de l’App Store, reste utilisable en secours par ceux qui l’ont déjà.

## Première installation

1. Ouvrez **Appareils Apple** sur le PC. Branchez et déverrouillez l’iPhone, confirmez **Faire confiance** sur l’iPhone et vérifiez qu’il apparaît sur le PC. Utilisez un réseau privé de confiance avec accès à Internet.
2. Lancez **LunaStore-Companion.exe**. Le fichier contient l’IPA. Windows peut indiquer un éditeur inconnu car l’exécutable ne porte pas de signature Authenticode. Vérifiez la provenance et l’empreinte de l’exécutable. Aucun droit administrateur n’est demandé par le compagnon.
3. Cliquez sur **Détecter**, vérifiez les six derniers caractères de l’identifiant et choisissez **Connexion**. Lisez la notice Anisette. Saisissez les informations Apple et le second facteur dans la fenêtre locale uniquement. Si aucune équipe n’apparaît, vérifiez les accords sur [le portail Apple](https://developer.apple.com/account/).
4. Sélectionnez votre équipe, puis **Installer ou renouveler LunaStore**. Confirmez le bon iPhone. Cette opération peut enregistrer l’appareil, demander un certificat de développement et utiliser un App ID. Aucune révocation automatique. Le compagnon vérifie ensuite l’identifiant et la version sur l’iPhone.
5. Si iOS le demande, activez **Réglages › Confidentialité et sécurité › Mode développeur**, redémarrez et confirmez. Si nécessaire, approuvez le développeur dans **Réglages › Général › VPN et gestion de l’appareil**. Ouvrez LunaStore.

## Un seul certificat pour le PC et l’iPhone

Un compte gratuit n’obtient qu’un certificat de développement. Quand la fenêtre Windows installe LunaStore, elle dépose sa clé de signature dans le dossier privé de l’app par le câble USB. Au premier besoin, LunaStore la range dans le trousseau si elle correspond à un certificat du compte, puis efface le fichier. Connectez le même compte Apple des deux côtés.

## Si un certificat est indisponible

Avec le compagnon 1.0.1, cliquez sur **Connexion**, choisissez l’équipe et ouvrez **Certificats**. Le diagnostic consulte Apple et compare les certificats à la clé LunaStore de ce compte dans le Gestionnaire d’identifiants. Il ne demande pas de nouveau certificat et ne lit pas les clés de Sideloadly. Le nom de machine affiché est indicatif. Une date dans le futur ne suffit pas pour garantir qu’un profil sera accepté.

- **Clé compatible** indique qu’un certificat de cette équipe correspond à la clé locale. Relancez l’installation. LunaStore le réutilise même si Apple omet ou renomme la machine.
- **Autre clé** indique que LunaStore ne peut pas utiliser ce certificat sur ce PC. Un certificat Sideloadly peut apparaître ainsi. Ce résultat seul ne confirme pas une limite.
- **Apple 7460** pendant une demande indique que le quota de certificats est atteint. Pour conserver les installations existantes, utilisez une autre équipe autorisée ou un autre compte Apple personnel disposant d’une capacité suffisante. Utilisez ensuite la même équipe sur l’iPhone. Le PC et l’iPhone créent des clés distinctes. Si la limite survient sur l’iPhone, le mode ordinateur reste possible avec le certificat du PC.
- **cert_pending** indique une demande acceptée dont le certificat n’est pas encore visible. Patientez quelques minutes, puis cliquez sur **Certificats**. **cert_list** et **cert_request** concernent la communication avec Apple. Vérifiez le réseau, la session, l’équipe et les accords du compte.
- **cert_read**, **cert_key** et **cert_save** concernent le stockage local. Gardez le même utilisateur Windows et ne supprimez pas les clés existantes. **cert_chain** concerne la vérification de la chaîne de certification.

Ne révoquez aucun certificat sur la seule base du premier message. [Apple précise que la révocation invalide les profils associés](https://developer.apple.com/help/account/certificates/revoke-a-certificate/). En cas de besoin, transmettez uniquement le code entre crochets et l’éventuel numéro Apple. Ne partagez ni clé, ni mot de passe, ni fichier de jumelage.

## Passer sur l’iPhone et éteindre le PC

1. Sur le PC, laissez la même équipe sélectionnée. Ouvrez LunaStore sur l’iPhone, gardez-le déverrouillé et cliquez sur **Préparer l’iPhone** dans le compagnon. Confirmez le transfert. Le QR concerne uniquement le mode ordinateur.
2. Connectez le Wi-Fi sur l’iPhone. Secours avec LocalDevVPN uniquement : Autorisez le réseau local. L’adresse de l’appareil dans le VPN doit être `10.7.0.1`. Le port RemotePairing proposé est `49152`. Si le port a changé, utilisez le port attribué à votre appareil dans les réglages de LunaStore.
3. Dans **LunaStore › Réglages › Signer sur l’iPhone**, activez le mode puis touchez **Utiliser le jumelage USB**. L’app vérifie l’identité de l’iPhone via un tunnel RemotePairing et lit l’identifiant avec le service Lockdown. Comparez les six derniers caractères. Après succès, elle enregistre la clé dans le trousseau de cet appareil et retire le fichier temporaire. Si le transfert est indisponible, vous pouvez importer votre propre fichier RemotePairing exporté par [iLoader](https://github.com/nab138/iloader). Un ancien fichier Lockdown seul ne suffit pas. Ne publiez jamais ce fichier, ne l’envoyez pas à un tiers et supprimez les copies exportées après import.
4. Sur l’iPhone, lisez la notice Anisette, connectez le même compte Apple et effectuez le deuxième facteur. Choisissez la même équipe. Une équipe différente peut produire une autre identité d’app et rendre impossible le renouvellement de LunaStore. Une clé de signature propre à l’iPhone peut consommer un certificat supplémentaire. Le logiciel ne révoque aucun certificat automatiquement.
5. Une fois le jumelage vérifié et l’équipe choisie, fermez le compagnon, débranchez l’iPhone et éteignez le PC. Dans **Découvrir** ou **Mes apps › Importer un IPA**, sélectionnez une app autorisée et vérifiez le résumé. Après validation, LunaStore demande les profils à Apple, signe le paquet, le transfère via AFC, puis vérifie l’identifiant et le numéro de build auprès du service d’installation. L’IPA reste sur l’iPhone en mode local.
6. **Mes apps › Renouveler LunaStore** utilise la copie originale ajoutée pendant l’installation par le compagnon Windows de cette version. Le bouton n’apparaît pas si l’app a été installée sans cette copie. iOS peut arrêter LunaStore pendant son remplacement. Relancez-la et vérifiez son ouverture. Renouvelez avant expiration. Tant que vous avez accès au PC, faites un premier essai sans câble.

### Pour les renouvellements suivants

Gardez le Wi-Fi, Internet et le VPN local disponibles. Après un redémarrage de LunaStore, touchez **Vérifier le jumelage**, puis reconnectez votre compte Apple. Le mot de passe n’est pas mémorisé. La session active est nécessaire pour les renouvellements. iOS peut interrompre ou reporter les tâches d’arrière-plan. Privilégiez un renouvellement manuel avant expiration. Les données de jumelage, les clés de développement et les données persistantes Anisette utilisent le trousseau. **Oublier le jumelage de l’iPhone** retire la copie de jumelage et termine la session, sans révoquer le certificat Apple.

Si l’app est déjà expirée, utilisez **Installer ou renouveler LunaStore** sur le PC avec la même équipe. Si le jumelage devient invalide, recommencez **Préparer l’iPhone**. Une mise à jour iOS peut modifier le port, invalider une association ou rendre les services indisponibles. Le test TCP seul ne valide pas le jumelage. Les apps nécessitant des droits spéciaux peuvent ne pas fonctionner.

## Autre possibilité avec l’ordinateur connecté

Désactivez **Signer sur l’iPhone** dans Réglages pour utiliser le mode compagnon. Aucun basculement automatique ni envoi de l’IPA à un ordinateur en cas d’échec du mode iPhone.

- Sur le PC, sélectionnez l’adresse IPv4 du réseau partagé avec l’iPhone. Cliquez sur **Afficher le QR code**. Si le pare-feu demande un accès, limitez-le au réseau privé de confiance. Aucune redirection de port sur la box.
- Sur l’iPhone, ouvrez **LunaStore › Réglages › Compte Apple et ordinateur › Scanner le QR code**. Autorisez la caméra et le réseau local. Vérifiez l’adresse, puis touchez **Vérifier et enregistrer**. Le code texte complet sous le QR est une autre possibilité. Contrôlez l’équipe et l’iPhone.
- Pour installer une autre app, utilisez **Découvrir** ou **Mes apps › Importer un IPA**. Réservez cette opération aux apps de provenance sûre que vous êtes autorisé à signer. Contrôlez le résumé avant d’accepter. La communication avec le PC passe par HTTPS sur le réseau local. La communication du PC avec iOS passe par USB, câble branché.
- Gardez la session Windows ouverte, le PC éveillé et l’iPhone connecté pour les installations et les renouvellements. Après avoir fermé le compagnon, reconnectez-vous avec la même équipe et relancez le partage via **Afficher le QR code**. Un nouveau scan est nécessaire en cas de changement d’adresse, de certificat, d’équipe ou de révocation.
- Pour renouveler LunaStore elle-même, utilisez **Installer ou renouveler LunaStore** avec la même équipe, y compris si l’app ne démarre plus. L’installation initiale depuis le PC ne crée pas de ligne dans **Mes apps**. Pour demander un renouvellement depuis l’iPhone, importez le fichier LunaStore.ipa strictement identique à la copie intégrée. iOS peut arrêter LunaStore pendant son remplacement. Utilisez **Activité** après relance. La planification iOS et la prolongation effective du profil ne sont jamais garanties.

## Confidentialité et limites

L’authentification Apple passe par [isideload](https://github.com/nab138/isideload) et des interfaces non officielles susceptibles de changer. Avec votre accord, le fournisseur Anisette tiers `mac-ani.jkcoxson.com` traite les données techniques nécessaires à cette authentification. Ne communiquez ni mot de passe ni code de vérification dans une conversation, un ticket ou une capture. Le mot de passe n’est pas écrit sur disque par le compagnon. Fermer le programme arrête la session en mémoire. Les informations Anisette et l’identité de développement persistent dans le Gestionnaire d’identifiants Windows. Supprimer l’identité peut rendre un certificat inutilisable.

Le QR donne le droit de demander une installation sur l’appareil sélectionné. Ne le partagez pas. **Arrêter le partage** ferme le serveur. **Révoquer ce jumelage** invalide le code de ce couple appareil, équipe et adresse. La clé TLS et le jeton sont chiffrés avec DPAPI dans `%LOCALAPPDATA%\LunaStore`. Le serveur écoute l’adresse sélectionnée sur le port TCP 8743. L’app vérifie l’empreinte du certificat et utilise son trousseau.

Sous Windows, le préfixe est `ls.<équipe en minuscules>.` suivi de l’identifiant d’origine. Conservez la même équipe et faites une sauvegarde avant de remplacer une app. Une installation Xcode sous un autre identifiant n’est pas migrée. La signature limite les droits à ceux d’une app de développement de base. Les noms des droits XML d’origine sont affichés à titre indicatif. Groupes partagés, iCloud, notifications push et autres capacités particulières peuvent manquer. Pas d’app chiffrée, d’app Watch imbriquée ni d’extension imbriquée. Les quotas, le second facteur, les certificats et les profils dépendent d’Apple. L’authentification réelle et l’installation physique restent à tester.

## Recompiler sans Mac personnel

Pour un utilisateur de l’exécutable, cette section est facultative. Pour les développeurs, lancer **Actions › iOS › Run workflow** dans le dépôt. Le job macOS compile l’IPA sans secret de signature. Le job Windows des lancements manuels incorpore cette IPA dans le compagnon et exécute les tests. Les identifiants Apple ne doivent jamais être fournis à GitHub.

En local, récupérer l’artefact **LunaStore-unsigned**, placer son fichier dans `build/LunaStore.ipa` et utiliser Python 3.11 x64 avec Tcl/Tk, Rust stable MSVC, les outils de build Visual Studio pour C++ et le SDK Windows. Depuis la racine du dépôt sous PowerShell, exécuter `./Companion/build_windows.ps1`. Les fichiers se trouvent dans `build/Windows`. Le diagnostic intégré ne se connecte pas à Apple.

Le moteur iOS est compilé avec Rust pour aarch64-apple-ios par Tools/build-ipa.sh. Le simulateur est réservé à l’interface et ne charge pas ce moteur. Pour une compilation manuelle avec le moteur, utiliser ce script avec Xcode 26, Python 3 et rustup sur un hôte macOS ou lancer le workflow iOS. Le transport USB et RemotePairing utilisent [idevice](https://github.com/jkcoxson/idevice). La signature utilise [apple-codesign-quick](https://github.com/Dadoum/apple-crates) 0.1.0 sous [LGPL 2.1 ou ultérieure](LGPL-2.1.txt). Les sources de cette bibliothèque, du moteur et les notices sont dans Licences-et-sources.zip. Pour modifier et rééditer les liens, placer la bibliothèque à côté de Companion, ajouter `[patch.crates-io]` puis `apple-codesign-quick = { path = "../../apple-codesign-quick-0.2.0" }` à Companion/windows/Cargo.toml. Régénérer le verrou avec `cargo update --manifest-path Companion/windows/Cargo.toml -p apple-codesign-quick`, puis relancer le script dans le dépôt.

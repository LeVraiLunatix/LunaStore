# Décisions d’architecture du 12 décembre 2026

## Mode iPhone

Le binaire ARM64 relie Swift au moteur Rust par un canal interne au processus. L’app vérifie le jumelage sur l’adresse du VPN local, établit un tunnel RemotePairing, puis utilise Remote Service Discovery pour Lockdown, AFC et Installation Proxy. L’accès aux services est indépendant de la signature auprès d’Apple. La vérification du port seul ne suffit pas. La clé de jumelage est distincte du QR de connexion à un ordinateur. Le compte Apple et le certificat de développement de l’iPhone sont indépendants de la session sur Windows.

Le [guide de mise en route](Windows.md) précise les prérequis, les dépendances, les données confiées au fournisseur Anisette, le renouvellement avant expiration et les situations exigeant un retour au PC. L’architecture utilise [idevice](https://github.com/jkcoxson/idevice) et [isideload](https://github.com/nab138/isideload). Les documents [SideStore](https://docs.sidestore.io/docs/installation/prerequisites.html) et [AltStore Classic](https://faq.altstore.io/altstore-classic/altserver) décrivent des prérequis différents. Aucun des deux stores n’est nécessaire au fonctionnement du moteur LunaStore.

## Mode ordinateur

Le [compagnon Windows](Windows.md) permet la première installation, le jumelage HTTPS par QR et le renouvellement USB sans Mac personnel. La signature et les profils passent par isideload et apple-codesign-quick, le transfert et la vérification par idevice. Le service tiers Anisette est annoncé avant connexion. La validation sur appareil physique reste à faire. Le tableau suivant détaille le chemin Mac historique.

| Fonction | Exécutant et limites |
|---|---|
| Catalogues, bibliothèque, import, SHA-256, rappels | iPhone. Les données reflètent les installations confirmées par le compagnon, sans inventaire des autres applications. |
| Compte, deuxième facteur, session, équipe | Xcode sur le Mac personnel. Aucun formulaire de mot de passe dans LunaStore. Une seule équipe explicitement choisie par instance. |
| App IDs, certificat, profil, appareil | Signature automatique de Xcode pour une cible minimale par identifiant. Les capacités spéciales demandent des profils adaptés. Ni révocation automatique ni modification des quotas. |
| IPA, extensions, frameworks, signature | Inspection avant accord et signature sur le Mac avec les outils Apple. Les exécutables reçus ne sont jamais lancés. |
| Installation et renouvellement | CoreDevice via devicectl sur le Mac jumelé. Réinstallation en place sous la même identité. Une sauvegarde reste recommandée. |
| VPN | Ouverture de LocalDevVPN et test TCP facultatif. Aucune session RemotePairing autonome. Le chemin Mac n’exige aucun VPN. |
| Arrière-plan | iOS planifie les tentatives. Une suspension ou l’expiration de la session Xcode peut interrompre le suivi. |
| Activation et suppression | Pas d’effacement distant des données ni de sauvegarde opaque. Suppression par iOS, retrait du suivi séparé. |

## Analyse des références

- [AltStore et AltServer](https://github.com/altstoreio/AltStore/tree/56854e6), AGPLv3. AppManager orchestre les opérations. ALTDeviceManager transfère avec AFC puis appelle installation_proxy. [libimobiledevice](https://github.com/libimobiledevice/libimobiledevice), bibliothèque LGPL 2.1, dépend notamment de libplist et usbmuxd. Ici le transport est confié à [CoreDevice](https://developer.apple.com/documentation/xcode/xcode-command-line-tool-reference).
- Le lien altstoreio/AltSign ne répondait pas. Son sous-module [rileytestut/AltSign](https://github.com/rileytestut/AltSign/tree/1c44cfd) indique MIT dans le podspec, sans fichier LICENSE racine constaté. ALTSigner utilise ldid et les profils par bundle. Ici codesign et les [droits du profil](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles) déterminent la signature.
- [SideStore](https://github.com/SideStore/SideStore/tree/6133825), AGPLv3, sépare aussi signature et installation. Sa [documentation](https://github.com/SideStore/SideStore-Docs/blob/main/docs/troubleshooting/common-issues.mdx) décrit le jumelage distant. Le [dépôt LocalDevVPN](https://github.com/jkcoxson/LocalDevVPN) indique une licence spécifique StosVPN et un retrait de l’App Store. Son schéma localdevvpn://enable demande une connexion. Le port joignable ne prouve ni le fournisseur du VPN ni l’authentification. Les changements [signalés sous 26.4+](https://github.com/SideStore/SideStore/issues/1698) rendent un simple test lockdown insuffisant.
- [Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account/) impose notamment 10 App IDs et des profils sur 7 jours. [AltStore Classic](https://faq.altstore.io/altstore-classic/your-altstore) documente 3 apps actives, LunaStore comprise. Les extensions peuvent consommer d’autres identifiants. Pour les équipes payantes, lire l’échéance réelle et les décisions du portail. [BackgroundTasks](https://developer.apple.com/documentation/backgroundtasks/bgapprefreshtask) ne garantit aucun horaire.

Aucun code de ces projets n’est redistribué. Aucune compatibilité matérielle avec une révision précise d’iOS 26 n’est certifiée sans test sur appareil.

## Sources vérifiées

- [Sona](https://github.com/trysona/sona/releases/latest/download/source.json) est publié par le [projet Sona](https://github.com/trysona/sona/releases). Réponse observée com.sona.encre, 3.0.262.
- [Drivecord](https://raw.githubusercontent.com/LeVraiLunatix/drivecord-releases/main/source.json) vient du [catalogue CordLauncher](https://github.com/LeVraiLunatix/cordlauncher/blob/main/public/apps.json). Réponse observée com.lunatix.drivecord, 1.0.67. Aucun flux général Cord vérifié. Les autres produits ne sont pas ajoutés par déduction.

Les numéros ci-dessus documentent une vérification ponctuelle. L’app relit les flux. Une connexion HTTPS ne garantit pas la sûreté d’un binaire.

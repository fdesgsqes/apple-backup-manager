# Apple Backup Manager pour macOS

Back up your Photos library and iPhone over USB on Apple Silicon. Build with `bash Scripts/build.sh` and run tests with `bash Scripts/tests.sh`. Start with a three-item export and verify the copies before scheduling backups. Independent project with a French interface.

Version locale 1.6, Apple Silicon, interface française. L’application utilise PhotoKit de macOS pour la photothèque et libimobiledevice pour les sauvegardes USB. Ce projet indépendant n’est pas édité par Apple.

## Premier essai

1. Ouvrir Apple Backup Manager depuis Applications. Choisir Photos et vérifier le dossier de destination.
2. Choisir « Autoriser l’accès à Photos… ». La fenêtre macOS gère l’autorisation. Le niveau PhotoKit requis pour lire la photothèque est « lecture et écriture ». L’application effectue uniquement des lectures dans Photos. Elle n’utilise aucun identifiant, code ou mot de passe Apple. Pour modifier ce choix, ouvrir Réglages Système → Confidentialité et sécurité → Photos.
3. Choisir « Essayer sur 3 éléments » pour copier jusqu’aux trois éléments visibles les plus récents correspondant au filtre. Les vidéos peuvent être volumineuses. Vérifier les fichiers via « Ouvrir le dossier ». L’essai ne lance aucune copie complète.
4. Si l’essai convient et si le disque dispose de suffisamment d’espace, choisir « Sauvegarder les photos » et confirmer. Les sauvegardes périodiques démarrent après la première réussite complète si le réglage est activé. Le passage depuis une version antérieure à PhotoKit nécessite une première confirmation manuelle.
5. Pour l’iPhone, utiliser un câble de données USB, déverrouiller, accepter la confiance puis sélectionner l’appareil. Fermer toute opération de sauvegarde Finder. Vérifier la destination et le chiffrement, puis choisir « Sauvegarder maintenant ». Ne débrancher le câble qu’après vérification finale. Une confirmation est demandée pour chaque démarrage manuel.

## Programmer les sauvegardes photo

Dans Photos, choisir « Régler la fréquence… » ou aller directement dans Réglages → Photos. Activer les sauvegardes automatiques, puis choisir l’heure locale du Mac et la fréquence.

- Tous les jours à l’heure choisie.
- Toutes les semaines, le jour choisi.
- Tous les mois, du 1er au 31. Si le mois est trop court, la sauvegarde se fait le dernier jour, puis revient au jour choisi le mois suivant.

Le passage depuis la version 1.4 remplace le délai en minutes par une copie quotidienne à 19 h. L’interrupteur, le dossier, le classement, le filtre et l’historique sont conservés. Une modification de fréquence ou d’heure s’applique à partir du prochain créneau sans lancer de copie immédiate. Si macOS redemande l’accès, utiliser « Autoriser l’accès à Photos… » dans Photos. La date de la prochaine sauvegarde apparaît dans Photos et Réglages.

Laisser l’application ouverte, éventuellement en arrière-plan. Si le Mac est en veille, hors ligne ou occupé par une autre sauvegarde, une seule copie de rattrapage est lancée dès que les conditions le permettent. L’app vérifie aussi les échéances au démarrage. Une heure absente au printemps est reportée au premier instant disponible. À l’automne, l’heure répétée ne déclenche qu’une sauvegarde.

## Suivre les suppressions de Photos et d’iCloud

Dans Photos ou Réglages, activer « Suivre les suppressions de Photos et d’iCloud ». L’accès complet à Photos est nécessaire. Le premier inventaire reconnaît les copies déjà présentes, sans télécharger ni déplacer de fichier. Il ne revient pas sur les suppressions antérieures. Le suivi concerne aussi les suppressions effectuées directement dans Photos sur le Mac. La suppression d’une copie locale n’efface rien dans Photos.

Lors des sauvegardes complètes manuelles ou programmées, l’app vérifie les suppressions signalées par PhotoKit depuis le dernier relevé. Attendre la synchronisation de la photothèque du Mac avant de lancer une sauvegarde manuelle. L’app déplace les fichiers suivis correspondants dans la Corbeille du Mac, y compris les ressources associées aux Live Photos. L’essai sur trois éléments ne retire rien. Le dossier suit donc les suppressions et ne constitue plus une archive indépendante contre une erreur de manipulation. Pour récupérer une copie, utiliser la Corbeille avant qu’elle ne soit vidée. Si l’original est restauré dans Photos, la prochaine sauvegarde peut à nouveau le copier.

Un élément simplement absent de la liste, hors filtre ou masqué ne suffit pas à déclencher le retrait. L’app vérifie le marqueur de l’export, le chemin, le volume, le numéro de fichier, la taille et la date de modification. Elle ne relit pas le contenu pour une comparaison cryptographique. Les originaux non reconnus, les copies modifiées détectées et les fichiers sans marqueur restent en place. Lorsque l’historique de PhotoKit est indisponible ou expiré, l’app réinitialise son repère et conserve les fichiers dont la suppression n’a pas pu être confirmée. Un inventaire vide ou une erreur de transfert bloque la phase de retrait. Sur un volume sans Corbeille utilisable, l’app signale l’échec sans effacement définitif de secours. Un arrêt pendant le retrait laisse les fichiers déjà déplacés dans la Corbeille.

Le dossier privé de l’app conserve le fichier SuiviPhotos.json avec les chemins relatifs, des empreintes d’identifiants, les caractéristiques des fichiers et un repère de l’historique Photos. Désactiver le suivi empêche tout retrait ultérieur. Une nouvelle activation refait l’inventaire. Changer la destination, le classement ou le filtre désactive le suivi.

## Veille et arrêt d’une copie photo

Pendant un export, l’app demande à macOS de différer la veille automatique du Mac pour inactivité. L’écran peut s’éteindre et les réglages d’énergie ne changent pas. Une mise en veille explicite reste possible. Si macOS annonce la veille, l’app suspend les transferts. Elle reprend la même sélection environ trois secondes après le réveil, en recommençant le fichier en cours. Laissez le disque de destination connecté.

« Arrêter » annule aussi une reprise en attente. L’app retire son fichier temporaire et conserve les fichiers terminés. Pour poursuivre, choisir « Sauvegarder les photos ». La copie vérifie les fichiers déjà présents. Un arrêt volontaire ou un échec reporte la prochaine tentative automatique au prochain horaire programmé. Une reconnexion du réseau ou un réveil ne raccourcit pas ce délai.

L’absence de données et de progression de PhotoKit pendant trois minutes met fin à la demande et affiche une erreur. Relancer la copie après avoir vérifié l’accès à Photos et au réseau. Une interruption brutale du processus ou un redémarrage du Mac perd la position en mémoire.

## Dossiers et conservation

Par défaut, les copies vont dans `~/Pictures/Photo Backups/` et `~/iPhone Backups/`. Utiliser « Ouvrir le dossier » pour les retrouver. Pour un disque externe, sélectionner un dossier réservé aux sauvegardes. Une destination indisponible bloque la copie. Si le volume se déconnecte, le rebrancher au même emplacement et actualiser.

PhotoKit parcourt la photothèque système du Mac selon les autorisations accordées. Pour accéder à des éléments iCloud, activer Photos iCloud dans la photothèque système et attendre que Photos affiche les éléments. Les originaux distants sont récupérés à la demande. Les éléments masqués sont exclus. L’export concerne les fichiers originaux, notamment les ressources alternatives RAW ou JPEG et la vidéo associée aux Live Photos quand elles sont fournies par PhotoKit. Les albums, les retouches et les préférences de Photos ne sont pas sauvegardés par cet export. La conservation des copies après suppression dans Photos dépend du réglage de suivi des suppressions.

Les dates de prise de vue sont interprétées dans le fuseau horaire du Mac. Les éléments sans date ont leur propre dossier sauf en classement plat. Le nom comporte une empreinte de l’identifiant local. Un changement de photothèque, de date, de classement ou de source peut donc produire une seconde copie. La publication sans remplacement est précédée d’une écriture dans un fichier temporaire privé. Une ressource déjà publiée est reconnue par son nom et sa taille mémorisée dans un attribut étendu. Une altération à taille identique n’est pas détectée par ce contrôle. Un disque sans attributs étendus peut nécessiter un nouveau téléchargement et une comparaison du contenu. L’arrêt conserve les fichiers terminés. Une fermeture brutale peut laisser un fichier temporaire masqué. Les exports sont des fichiers ordinaires dans le dossier choisi. Ils ne sont pas protégés par le mot de passe de la sauvegarde iPhone.

La première copie iPhone est complète au sens du protocole Apple. Certaines données déjà synchronisées avec iCloud ou protégées par iOS peuvent être exclues. Pour le chiffrement, utiliser l’option du Finder « Chiffrer la sauvegarde locale ». Cette activation peut elle-même déclencher une copie Finder. Laisser cette opération se terminer. Conserver le mot de passe en lieu sûr. Sans lui, la restauration peut devenir impossible. Le réglage « Exiger le chiffrement » refuse le lancement si l’état est inconnu ou désactivé.

Sur APFS, l’application clone le dossier de l’appareil pour la mise à jour. Elle vérifie la confirmation du moteur, l’identité, la date, le statut terminé, le manifeste et la présence de la base avant publication. La version antérieure reste dans un dossier Version-. Les versions consomment progressivement de l’espace. Il n’existe aucune purge automatique. Sur un autre système de fichiers, l’absence de clonage ou d’échange atomique peut imposer une copie complète dans une autre destination vide. Une interruption brutale peut laisser un répertoire caché .abm-. Ne jamais en supprimer le contenu sans identifier les versions disponibles.

## Suivre une sauvegarde

Pendant le transfert, le compteur mesure environ toutes les quatre secondes le volume logique et le nombre de fichiers dans le dossier temporaire Snapshot. L’intervalle augmente sur les disques plus lents. Le débit récent se calcule à partir de deux mesures successives. Ces valeurs sont indicatives et peuvent différer de la place finale occupée. Les fichiers d’une ancienne copie clonée sont exclus. Sans dossier temporaire lisible, les chiffres ne s’affichent pas.

Le moteur peut indiquer la progression d’un lot de fichiers. La barre « Lot en cours » revient à zéro au lot suivant. Seule une valeur globale explicitement communiquée peut être utilisée pour toute la sauvegarde. L’espace occupé dans l’iPhone ne permet pas de déduire ce pourcentage. La fin du transfert est suivie du contrôle local.

La préparation pour le Finder vérifie deux fois le contenu, une première fois sur l’original, puis sur la copie. Le pourcentage indique la fraction des octets lus pour la passe affichée. La confirmation finale exige la concordance des deux empreintes et la publication de la copie. En cas d’interruption de cette seule étape, utilisez « Préparer pour le Finder… » dans Restauration pour reprendre la préparation à partir de la sauvegarde locale.

## Restauration avec le Finder

La première copie locale reste manuelle. Par défaut, après chaque sauvegarde iPhone réussie, une seconde opération prépare une archive datée dans le dossier du Finder. Le réglage se trouve dans Restauration. Si un disque externe sert de destination locale, la copie Finder reste sur le Mac et peut nécessiter autant d’espace que la sauvegarde entière. Désactivez la préparation automatique si vous ne voulez garder les données que sur ce disque.

1. Utilisez « Tester l’accès » avant la première sauvegarde. Ce test n’écrit rien. Si nécessaire, sélectionnez le dossier Backup de MobileSync avec « Autoriser le dossier… ». Les protections de macOS peuvent empêcher l’accès même après sélection. L’app ne modifie aucun droit système.
2. Après la sauvegarde, vérifiez les deux lignes de l’historique. Une erreur de préparation conserve la sauvegarde locale. Dans Restauration, choisissez sa date et relancez « Préparer pour le Finder… » sans reconnecter l’iPhone. « Comparer les copies » relit seulement les deux dossiers.
3. Branchez et déverrouillez l’iPhone. Dans le Finder, ouvrez Général → Gérer les sauvegardes. Vérifiez la date, le cadenas si le chiffrement était activé et le chemin avec « Afficher dans le Finder ». Le nom attendu est l’identifiant de l’appareil suivi de la date et de l’heure UTC au format -AAAAMMJJ-HHMMSS. La reconnaissance de cette convention par le Finder doit être vérifiée sur ce Mac.
4. Le test s’arrête ici. Ne réinitialisez pas l’iPhone pour vérifier la liste. Une restauration réelle sur un appareil compatible dédié serait nécessaire pour tester la récupération. Conservez une sauvegarde indépendante et le mot de passe de chiffrement.

Le chemin Apple est `~/Library/Application Support/MobileSync/Backup/`. Les copies datées y restent après la désinstallation. Aucune version n’est supprimée automatiquement. L’app refuse les dossiers symboliques de destination et les collisions de contenu. Elle prépare un clone APFS ou une copie complète si nécessaire, compare les empreintes SHA-256 des fichiers et chemins, puis publie le dossier sans remplacement. Un clone sur le même disque ne protège pas contre la panne de ce disque. Un arrêt brutal peut laisser un répertoire temporaire masqué. Les deux opérations sont séparées pour que la copie locale reste utilisable même en cas d’échec de la seconde.

## Automatisation et confidentialité

L’application doit être lancée depuis Applications pour automatiser. Fermer la fenêtre laisse le processus actif. Le menu permet de rouvrir la fenêtre et de quitter. Dans Réglages, activer si souhaité l’ouverture de session, les notifications ou la sauvegarde USB. Cette dernière exige une première réussite manuelle, l’autorisation individuelle et l’activation globale. Le délai proposé est de 15 secondes et l’intervalle de 24 heures. Le mode « Chaque connexion » ignore cet intervalle.

L’état privé se trouve dans `~/Library/Application Support/Apple Backup Manager/`. Le journal local contient les chemins et les identifiants des appareils. L’export de diagnostic n’inclut ni ces valeurs ni les messages bruts. La recherche de mises à jour USB contacte Homebrew. L’ancien composant photo identifié est placé dans la Corbeille lors de la mise à jour. La V1.6 ne lit pas le Trousseau et ne supprime aucune éventuelle entrée des anciennes versions.

## Retrait

Dans Réglages, choisir « Désinstaller… ». Cette action demande confirmation, désinscrit le lancement à l’ouverture de session, puis place l’application et ses composants privés dans la Corbeille. Les destinations de sauvegarde sont distinctes et conservées. En cas de refus macOS, vérifier les éléments d’ouverture, puis les éléments effectivement déplacés avant de reprendre.

## Recompilation

L’archive contient un projet Xcode, les sources Swift, les ressources et les scripts. Les outils en ligne de commande Apple suffisent sur le Mac testé. Les commandes ci-dessous concernent uniquement la reconstruction par un développeur.

- `bash Scripts/tests.sh` lance les tests isolés.
- `bash Scripts/build.sh` produit le bundle optimisé ARM64 et vérifie sa signature ad hoc.
- `/usr/bin/python3 Scripts/project.py` régénère le projet Xcode si les sources changent. La régénération de l’icône utilise AppKit et un script local d’assemblage ICNS. Python n’intervient pas dans le fonctionnement normal du gestionnaire.

Le bundle ne contient pas les dépendances lourdes. Sur un Mac sans composants, la commande « Installer le moteur USB » de Réglages utilise les téléchargements officiels, vérifie les empreintes des catalogues et teste les versions. Les outils de compilation Apple sont nécessaires pour relier les bibliothèques USB lors de cette installation. Aucun Homebrew global n’est installé. Les versions et empreintes des paquets effectivement installés sont dans Notices. Les catalogues évoluent, donc la reconstruction des dépendances à l’identique n’est pas garantie.

## Licence

[MIT](LICENSE) © 2026 fdesgsqes. Vous pouvez utiliser, modifier et redistribuer le code, y compris à des fins commerciales, en conservant la mention de copyright et le texte de la licence. Les composants tiers restent soumis à leurs licences respectives.

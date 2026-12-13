# mboa-pki

La PKI interne de Mboa Market, sur ta machine : une racine, une intermédiaire, et des certificats
émis à la demande par un pipeline Jenkins. Elle ne signe que tes noms (`<nom>.formationdevops.xyz`,
`mboa.internal`) : installée sur ton poste, sa racine ne peut pas te faire croire à un faux google.com.

```text
 Jenkins (pipeline pki-emettre, pki-revoquer)
    │  sudo -u pki pki-emettre …          (/etc/sudoers.d/mboa-pki : ces commandes, rien d'autre)
    ▼
 compte pki ── /srv/pki ── racine/          la racine : 10 ans, clé chiffrée, ne sert plus après pki-init
                         ├── intermediaire/ elle signe tout : 5 ans, pathlen:0, noms limités
                         ├── emis/<cn>/     ce qui est livré : cle.pem, certificat.pem, chaine.pem, complet.pem
                         ├── revoques/      les certificats révoqués, rangés
                         └── publics/       racine.crt, chaine.pem, crl.pem, certs/<série>.pem
```

## Installer

```bash
cd ~/mboa-pki
sudo ./installer      # le compte pki, /srv/pki, les commandes, la règle sudo de Jenkins, le minuteur
sudo pki-init         # la racine et l'intermédiaire, une seule fois : choisis la phrase de passe de la racine
```

`./installer` se relance sans risque après une modification des scripts : il ne touche pas aux
certificats.

## Les commandes

| Commande | Ce qu'elle fait |
|---|---|
| `sudo pki-init` | crée la racine (clé chiffrée par ta phrase de passe) et l'intermédiaire |
| `sudo pki-emettre --cn … --type … --duree … --renouveler oui` | émet un certificat ; `--essai` vérifie sans signer |
| `sudo pki-revoquer --cn … --raison …` | révoque, et republie la CRL ; `--essai` montre sans révoquer |
| `sudo pki-exporter --cn … > fichier.p12` | un PKCS#12 (clé + certificat + chaîne), mot de passe lu sur l'entrée |
| `sudo pki-lister` | tous les certificats : valides, révoqués, expirés |
| `sudo pki-renouveler --essai` | ce que le minuteur renouvellera, et quand |

Chaque commande a son `--help`. Tout se lit aussi dans `/srv/pki/journal` : qui a émis, révoqué ou
exporté quoi, depuis quel build.

## Les types

| Type | Usage (extendedKeyUsage) | Clé | Noms (SAN) |
|---|---|---|---|
| `serveur` | serverAuth : HTTPS, API, base de données | EC P-256 | au moins un DNS: ou IP: (le CN y est ajouté) |
| `client` | clientAuth : un client mTLS, une personne, un service | EC P-256 | libres |
| `serveur-client` | serverAuth + clientAuth : un nœud de cluster, de réplication | EC P-256 | au moins un DNS: ou IP: |
| `donnees` | keyEncipherment, dataEncipherment : chiffrer des données pour ce certificat | RSA 3072 | libres |
| `signature` | codeSigning : signer du code, des paquets, des artefacts | EC P-256 | libres |
| `email` | emailProtection : S/MIME | RSA 3072 | au moins un email: |
| `horodatage` | timeStamping (critique) : une autorité d'horodatage | EC P-256 | libres |
| `ocsp` | OCSPSigning : un répondeur OCSP | EC P-256 | libres |

Chaque type est un fichier de `profils/` : ce sont eux, et jamais la demande, qui décident des
extensions du certificat (`copy_extensions = none`).

## Les règles de la PKI

- **Les noms.** DNS : sous `<nom>.formationdevops.xyz` ou `mboa.internal`. IP : IPv4 privées (10/8,
  172.16/12, 192.168/16) ou 127/8. Email : `@<nom>.formationdevops.xyz` ou `@mboa.internal`. Ce sont
  les nameConstraints de la racine et de l'intermédiaire : la PKI refuse avant même de signer.
- **La durée.** De 1 à 397 jours, et jamais au-delà de l'intermédiaire.
- **Un nom, un certificat en service.** Un deuxième certificat pour le même CN est refusé, sauf avec
  `--remplacer oui` (REMPLACER dans le pipeline) : l'ancien est alors révoqué (superseded).
- **Le renouvellement.** `--renouveler oui` : le minuteur (`pki-renouveler.timer`, chaque nuit)
  réémet le certificat aux deux tiers de sa vie, avec une nouvelle clé. L'ancien reste valide
  jusqu'à sa fin, le temps que le service prenne le nouveau.
- **La CRL** (`/srv/pki/publics/crl.pem`) est republiée à chaque révocation, et chaque nuit : elle vaut
  sept jours.

## Les pipelines Jenkins

Jenkins a besoin des plugins **Pipeline** et **Git** (Manage Jenkins → Plugins). Puis, pour chacun :
New Item → le nom → **Pipeline** → *Pipeline script from SCM* → Git → l'adresse de ce dépôt sur
GitHub, branche `*/main` → *Script Path* :

| Job | Script Path | Ce qu'il demande |
|---|---|---|
| `pki-emettre` | `jenkins/emettre.Jenkinsfile` | CN, SAN, TYPE, DUREE, RENOUVELER, REMPLACER, P12 et son mot de passe |
| `pki-revoquer` | `jenkins/revoquer.Jenkinsfile` | CN ou SERIE, RAISON, puis une confirmation |

Le premier build de chaque job enregistre les paramètres (il finit en « not built ») : ensuite,
**Build with Parameters**. Les artefacts d'un build `pki-emettre` : le certificat, la chaîne, la
racine (et le PKCS#12 s'il est demandé). Jamais une clé en clair.

## Faire confiance à la racine, sur ton poste

Récupère `racine.crt` (artefact d'un build, ou `scp <compte>@<ip>:/srv/pki/publics/racine.crt .`), compare
son empreinte avec celle qu'a affichée `pki-init`, puis :

- **Windows** : double-clic → Installer le certificat → **Ordinateur local** → Placer tous les
  certificats dans le magasin suivant → **Autorités de certification racines de confiance**. Ou, dans
  un PowerShell administrateur : `Import-Certificate -FilePath .\racine.crt -CertStoreLocation Cert:\LocalMachine\Root`.
- **macOS** : `sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain racine.crt`.
- **Linux** : `sudo cp racine.crt /usr/local/share/ca-certificates/mboa-<nom>.crt && sudo update-ca-certificates`
  (curl, Python…). Chrome et Firefox sous Linux ont leur propre magasin : importe-la aussi dans leurs
  réglages (Autorités).
- **Firefox** sous Windows et macOS lit le magasin du système depuis sa version 120.

Puis ferme et rouvre le navigateur.

## Ce qui n'est jamais dans Git

Les clés, les certificats, les CRL : tout vit dans `/srv/pki`, sur la machine (`.gitignore`). Ce dépôt
ne contient que le code de la PKI et ses pipelines.

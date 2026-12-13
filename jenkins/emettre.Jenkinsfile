// pki-emettre : un certificat de la PKI de Mboa Market, à la demande.
//
// Jenkins demande, la PKI signe : les commandes pki-* tournent sous le compte pki (sudo -u pki, règle
// /etc/sudoers.d/mboa-pki). Jenkins ne lit jamais les clés de l'autorité, et ne garde que le public.
//
// Dans Jenkins : New Item → pki-emettre → Pipeline → Pipeline script from SCM → Git → ce dépôt,
// branche */main, Script Path : jenkins/emettre.Jenkinsfile. Le premier build enregistre les
// paramètres ; ensuite : Build with Parameters.
pipeline {
    // Le nœud de Jenkins lui-même : c'est sur cette machine que vit la PKI.
    agent { label 'built-in' }

    options {
        disableConcurrentBuilds()               // une émission à la fois (la PKI se verrouille aussi)
        buildDiscarder(logRotator(numToKeepStr: '100'))
        timeout(time: 10, unit: 'MINUTES')
        skipDefaultCheckout()                   // les scripts sont installés sur la machine : rien à cloner
    }

    parameters {
        string(name: 'CN', defaultValue: '', trim: true,
            description: 'Le nom commun. Un nom de machine (jenkins.<prénom>.formationdevops.xyz, api.mboa.internal), ou un nom de personne ou de service (nora, paiement).')
        string(name: 'SAN', defaultValue: '', trim: true,
            description: 'Les autres noms, séparés par des virgules : DNS:…, IP:…, email:… Pour un serveur, le CN y est ajouté tout seul. Exemple : DNS:www.mboa.internal, IP:10.0.0.5')
        choice(name: 'TYPE', choices: ['serveur', 'client', 'serveur-client', 'donnees', 'signature', 'email', 'horodatage', 'ocsp'],
            description: 'serveur : HTTPS · client : mTLS · serveur-client : les deux · donnees : chiffrer des données (RSA) · signature : signer du code · email : S/MIME (RSA) · horodatage : RFC 3161 · ocsp : un répondeur OCSP')
        choice(name: 'DUREE', choices: ['90', '1', '7', '30', '47', '180', '365', '397'],
            description: 'La durée de vie, en jours (397 au plus).')
        booleanParam(name: 'RENOUVELER', defaultValue: true,
            description: 'Renouvelé tout seul aux deux tiers de sa vie (pki-renouveler, chaque nuit).')
        booleanParam(name: 'REMPLACER', defaultValue: false,
            description: 'Si un certificat valide porte déjà ce nom : le remplacer. L’ancien est révoqué (superseded).')
        choice(name: 'P12', choices: ['non', 'moderne', 'compatible'],
            description: 'Livrer aussi un PKCS#12 (clé + certificat + chaîne), pour un poste ou une personne. compatible : pour macOS et les anciens Windows.')
        password(name: 'MOT_DE_PASSE_P12', defaultValue: '',
            description: 'Le mot de passe du PKCS#12 : 8 caractères au moins.')
    }

    environment {
        PKI = '/srv/pki'
        CMD = '/usr/local/sbin'
    }

    stages {
        stage('Paramètres') {
            steps {
                script {
                    if (params.CN?.trim()) {
                        def causes = currentBuild.getBuildCauses('hudson.model.Cause$UserIdCause')
                        env.DEMANDEUR = causes ? causes[0].userId : 'jenkins'
                        env.NOM = params.CN.trim().toLowerCase()
                        env.PRET = 'oui'
                        currentBuild.description = "${params.TYPE} · ${env.NOM} · ${params.DUREE} j"
                    } else {
                        currentBuild.result = 'NOT_BUILT'
                        currentBuild.description = 'paramètres enregistrés'
                        echo 'Pas de CN. Au premier lancement, Jenkins enregistre les paramètres : relance avec « Build with Parameters ».'
                    }
                }
            }
        }

        // Les paramètres passent au shell par l'environnement ("$CN"), jamais collés dans le texte de la
        // commande par Groovy : un CN piégé (« a; rm -rf / ») reste une simple valeur, que pki-emettre refuse.
        stage('Valider') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                sh '''
                    sudo -n -u pki "$CMD/pki-emettre" --essai \
                        --cn "$NOM" --san "$SAN" --type "$TYPE" --duree "$DUREE" \
                        --renouveler "$RENOUVELER" --remplacer "$REMPLACER"
                '''
            }
        }

        stage('Émettre') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                sh '''
                    sudo -n -u pki "$CMD/pki-emettre" \
                        --cn "$NOM" --san "$SAN" --type "$TYPE" --duree "$DUREE" \
                        --renouveler "$RENOUVELER" --remplacer "$REMPLACER" \
                        --par "$DEMANDEUR" --trace "$BUILD_TAG"
                '''
            }
        }

        stage('Vérifier') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                sh '''
                    d="$PKI/emis/$NOM"
                    openssl verify -CAfile "$PKI/publics/racine.crt" -untrusted "$d/chaine.pem" "$d/certificat.pem"
                    openssl x509 -in "$d/certificat.pem" -noout -subject -issuer -serial -dates \
                        -ext subjectAltName,keyUsage,extendedKeyUsage
                '''
            }
        }

        stage('PKCS#12') {
            when {
                allOf {
                    environment name: 'PRET', value: 'oui'
                    expression { params.P12 != 'non' }
                }
            }
            steps {
                // set +x : le mot de passe ne s'affiche pas dans la console ; il passe par l'entrée.
                sh '''
                    set +x
                    mkdir -p livraison
                    printf '%s' "$MOT_DE_PASSE_P12" | sudo -n -u pki "$CMD/pki-exporter" \
                        --cn "$NOM" --format "$P12" --par "$DEMANDEUR" --trace "$BUILD_TAG" > "livraison/$NOM.p12"
                '''
            }
        }

        stage('Livrer') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                sh '''
                    mkdir -p livraison
                    cp "$PKI/emis/$NOM/certificat.pem" "$PKI/emis/$NOM/chaine.pem" "$PKI/emis/$NOM/complet.pem" livraison/
                    cp "$PKI/publics/racine.crt" livraison/
                '''
                archiveArtifacts artifacts: 'livraison/*', fingerprint: true
            }
        }
    }

    post {
        always {
            deleteDir()     // rien ne traîne dans l'espace de travail : ce qui compte est dans les artefacts
        }
    }
}

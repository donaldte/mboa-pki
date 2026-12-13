// pki-revoquer : révoque un certificat de la PKI de Mboa Market, et publie la nouvelle CRL.
//
// C'est définitif. Le pipeline trouve le certificat, le montre, attend une confirmation (Révoquer ou
// Abort), puis révoque exactement la série montrée et vérifie qu'un client la refuse.
//
// Dans Jenkins : New Item → pki-revoquer → Pipeline → Pipeline script from SCM → Git → ce dépôt,
// branche */main, Script Path : jenkins/revoquer.Jenkinsfile.
pipeline {
    agent { label 'built-in' }

    options {
        disableConcurrentBuilds()
        buildDiscarder(logRotator(numToKeepStr: '100'))
        timeout(time: 30, unit: 'MINUTES')
        skipDefaultCheckout()
    }

    parameters {
        string(name: 'CN', defaultValue: '', trim: true,
            description: 'Le certificat en service de ce nom (son CN).')
        string(name: 'SERIE', defaultValue: '', trim: true,
            description: 'Ou sa série : sudo pki-lister sur la machine, ou la console du build qui l’a émis. Les deux : ils doivent concorder.')
        choice(name: 'RAISON', choices: ['keyCompromise', 'superseded', 'cessationOfOperation', 'affiliationChanged', 'unspecified'],
            description: 'keyCompromise : la clé a fuité · superseded : remplacé · cessationOfOperation : service arrêté · affiliationChanged : la personne est partie · unspecified : sans raison donnée')
    }

    environment {
        PKI = '/srv/pki'
        CMD = '/usr/local/sbin'
    }

    stages {
        stage('Paramètres') {
            steps {
                script {
                    if (params.CN?.trim() || params.SERIE?.trim()) {
                        def causes = currentBuild.getBuildCauses('hudson.model.Cause$UserIdCause')
                        env.DEMANDEUR = causes ? causes[0].userId : 'jenkins'
                        env.NOM = (params.CN ?: '').trim().toLowerCase()
                        env.PRET = 'oui'
                    } else {
                        currentBuild.result = 'NOT_BUILT'
                        currentBuild.description = 'paramètres enregistrés'
                        echo 'Ni CN ni série. Au premier lancement, Jenkins enregistre les paramètres : relance avec « Build with Parameters ».'
                    }
                }
            }
        }

        stage('Trouver') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                script {
                    // La série exacte : c'est elle, et elle seule, qui sera montrée, confirmée, puis révoquée.
                    env.CIBLE = sh(returnStdout: true, script: '''
                        sudo -n -u pki "$CMD/pki-revoquer" --trouver --cn "$NOM" --serie "$SERIE" --raison "$RAISON"
                    ''').trim()
                    currentBuild.description = "${params.RAISON} · ${env.NOM ?: env.CIBLE}"
                }
                sh 'sudo -n -u pki "$CMD/pki-revoquer" --essai --serie "$CIBLE" --raison "$RAISON"'
            }
        }

        stage('Confirmer') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                timeout(time: 15, unit: 'MINUTES') {
                    script {
                        // La réponse : le compte qui a cliqué Révoquer (pour le journal de la PKI).
                        def reponse = input(id: 'Confirmer', ok: 'Révoquer', submitterParameter: 'QUI',
                            message: "Révoquer la série ${env.CIBLE} ? C'est définitif.")
                        def qui = (reponse instanceof Map) ? reponse['QUI'] : reponse
                        env.CONFIRME_PAR = qui ?: env.DEMANDEUR
                    }
                }
            }
        }

        stage('Révoquer') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                sh '''
                    sudo -n -u pki "$CMD/pki-revoquer" --serie "$CIBLE" --raison "$RAISON" \
                        --par "$CONFIRME_PAR" --trace "$BUILD_TAG"
                '''
            }
        }

        stage('Vérifier') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                sh '''
                    # La CRL publiée contient la série…
                    openssl crl -in "$PKI/publics/intermediaire.crl" -noout -text | grep -A 4 "Serial Number: $CIBLE"
                    # … et un client qui lit la CRL refuse le certificat.
                    if openssl verify -crl_check -CAfile "$PKI/publics/racine.crt" \
                        -untrusted "$PKI/publics/intermediaire.crt" -CRLfile "$PKI/publics/intermediaire.crl" \
                        "$PKI/publics/certs/$CIBLE.pem"; then
                        echo "Le certificat passe encore la vérification : la révocation n'a pas marché." >&2
                        exit 1
                    fi
                    echo "Refusé, comme prévu : le certificat est révoqué."
                '''
            }
        }

        stage('Livrer la CRL') {
            when { environment name: 'PRET', value: 'oui' }
            steps {
                sh '''
                    mkdir -p livraison
                    cp "$PKI/publics/intermediaire.crl" "$PKI/publics/crl.pem" livraison/
                '''
                archiveArtifacts artifacts: 'livraison/*', fingerprint: true
            }
        }
    }

    post {
        always {
            deleteDir()
        }
    }
}

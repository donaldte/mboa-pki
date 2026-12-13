# shellcheck shell=bash disable=SC2034
# (SC2034 : ces variables servent aux scripts qui lisent ce fichier.)
# commun.sh : ce que les commandes pki-* partagent. Lu par « source », jamais lancé seul.
# Posé dans /usr/local/lib/mboa-pki/ par ./installer.

PKI=/srv/pki
PKI_PARTAGE=/usr/local/share/mboa-pki
export LC_ALL=C.UTF-8 PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Les types de certificats : leur algorithme de clé, et ce qu'ils exigent comme noms (SAN).
#   requis : au moins un DNS: ou un IP: (un serveur sans SAN est refusé par les navigateurs)
#   email  : au moins un email:
#   libre  : comme on veut
declare -A TYPE_CLE=(
	[serveur]=ec [client]=ec [serveur-client]=ec [donnees]=rsa
	[signature]=ec [email]=rsa [horodatage]=ec [ocsp]=ec
)
declare -A TYPE_SAN=(
	[serveur]=requis [client]=libre [serveur-client]=requis [donnees]=libre
	[signature]=libre [email]=email [horodatage]=libre [ocsp]=libre
)
TYPES="serveur client serveur-client donnees signature email horodatage ocsp"
RAISONS="keyCompromise superseded cessationOfOperation affiliationChanged unspecified"
DUREE_MAX=397

# --------------------------------------------------------------- messages
erreur() {
	printf 'Erreur : %s\n' "$*" >&2
	exit 1
}
ligne() { # ligne ÉTIQUETTE VALEUR… : « étiquette  valeur », alignées (les accents comptent pour un)
	local etiquette=$1
	shift
	printf '  %s%*s %s\n' "$etiquette" $((11 - ${#etiquette})) "" "$*"
}
refus() { # une demande invalide : code 2, pour que le pipeline s'arrête net
	printf 'Refusé : %s\n' "$*" >&2
	exit 2
}

# --------------------------------------------------------------- le compte pki
# Toutes les commandes travaillent en tant que pki, le seul compte qui lit les clés de l'autorité.
# Lancée par root (sudo pki-…), la commande se relance d'elle-même en pki ; par un autre compte, elle refuse.
en_tant_que_pki() {
	if [ "$(id -un)" = pki ]; then
		cd "$PKI" || erreur "$PKI n'existe pas : sudo ./installer, depuis ~/mboa-pki"
		umask 022
		return 0
	fi
	if [ "$(id -u)" -eq 0 ]; then
		id pki > /dev/null 2>&1 || erreur "le compte pki n'existe pas : sudo ./installer, depuis ~/mboa-pki"
		exec runuser -u pki -- "$0" "$@"
	fi
	erreur "lance-la avec sudo : sudo $(basename "$0") …"
}

# --------------------------------------------------------------- la configuration (écrite par pki-init)
charger_config() {
	local conf="$PKI/pki.conf"
	[ -r "$conf" ] || erreur "la PKI n'est pas encore créée : sudo pki-init"
	PKI_NOM=$(sed -n 's/^NOM=//p' "$conf")
	PKI_DOMAINE=$(sed -n 's/^DOMAINE=//p' "$conf")
	[[ $PKI_NOM =~ ^[a-z0-9-]{1,32}$ ]] || erreur "$conf : NOM illisible"
	[[ $PKI_DOMAINE =~ ^[a-z0-9.-]{3,100}$ ]] || erreur "$conf : DOMAINE illisible"
	# Les noms que la racine et l'intermédiaire ont le droit de signer (leurs nameConstraints).
	ESPACES_DNS=("$PKI_NOM.$PKI_DOMAINE" mboa.internal)
	DOMAINES_EMAIL=("$PKI_NOM.$PKI_DOMAINE" mboa.internal)
}

# --------------------------------------------------------------- un seul à la fois
# index.txt, la base de l'autorité, ne supporte pas deux signatures en même temps.
verrouiller() {
	exec 9> "$PKI/.verrou"
	flock -w 120 9 || erreur "une autre opération de la PKI est en cours : réessaie dans deux minutes"
}

journaliser() {
	printf '%s %s\n' "$(date --iso-8601=seconds)" "$*" >> "$PKI/journal"
}

# --------------------------------------------------------------- vérifier les entrées
# Tout ce qui arrive du pipeline finit dans une commande openssl et dans un fichier de
# configuration : on n'accepte que des caractères sûrs, et on le dit clairement sinon.
oui_non() { # oui_non VALEUR : écrit oui ou non
	case "${1,,}" in
	oui | true | yes | 1) echo oui ;;
	non | false | no | 0 | "") echo non ;;
	*) return 1 ;;
	esac
}

dans_l_espace() { # dans_l_espace NOM-DNS : vrai si la PKI a le droit de le signer
	local nom=${1#\*.} base
	for base in "${ESPACES_DNS[@]}"; do
		[ "$nom" = "$base" ] && return 0
		case "$nom" in *."$base") return 0 ;; esac
	done
	return 1
}

nom_dns_valide() { # étiquettes : minuscules, chiffres, tirets ; au moins un point ; *. seulement devant
	local nom=${1#\*.}
	[ "${#1}" -le 253 ] || return 1
	[[ $nom =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]
}

ip_privee() { # IPv4 privée (10/8, 172.16/12, 192.168/16) ou locale (127/8) : les nameConstraints
	local octet='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
	[[ $1 =~ ^$octet\.$octet\.$octet\.$octet$ ]] || return 1
	local a=${BASH_REMATCH[1]} b=${BASH_REMATCH[2]}
	[ "$a" = 10 ] || [ "$a" = 127 ] || { [ "$a" = 172 ] && [ "$b" -ge 16 ] && [ "$b" -le 31 ]; } ||
		{ [ "$a" = 192 ] && [ "$b" = 168 ]; }
}

email_valide() {
	local adresse=$1 domaine permis
	[[ $adresse =~ ^[a-z0-9._+-]{1,64}@([a-z0-9.-]+)$ ]] || return 1
	domaine=${BASH_REMATCH[1]}
	for permis in "${DOMAINES_EMAIL[@]}"; do
		[ "$domaine" = "$permis" ] && return 0
	done
	return 1
}

verifier_cn() { # le CN : 1 à 64 caractères, minuscules, chiffres, points, tirets
	local cn=$1
	[ -n "$cn" ] || refus "le CN est vide"
	[[ $cn =~ ^[a-z0-9]([a-z0-9.-]{0,62}[a-z0-9])?$ ]] ||
		refus "CN « $cn » : 1 à 64 caractères, en minuscules, chiffres, points et tirets (pas d'espace, pas de /)"
	case "$cn" in *..*) refus "CN « $cn » : deux points de suite" ;; esac
	# Un CN avec un point ressemble à un nom de machine : certains vérificateurs lui appliquent
	# les nameConstraints. Il doit donc être dans l'espace de la PKI.
	if [[ $cn == *.* ]] && ! dans_l_espace "$cn"; then
		refus "CN « $cn » : hors de l'espace de ta PKI (${ESPACES_DNS[*]}). Les autorités ne signent que ces noms."
	fi
}

normaliser_san() { # normaliser_san "TEXTE" TYPE : écrit « DNS:a, IP:b, email:c », ou refuse
	local brut=$1 type=$2 element genre valeur
	local -a sortie=() elements=()
	IFS=',' read -ra elements <<< "$brut"
	[ "${#elements[@]}" -le 20 ] || refus "SAN : 20 noms au plus"
	for element in "${elements[@]}"; do
		element=${element//[[:space:]]/}
		[ -n "$element" ] || continue
		case "$element" in
		[Dd][Nn][Ss]:*) genre=DNS valeur=${element#*:} ;;
		[Ii][Pp]:*) genre=IP valeur=${element#*:} ;;
		[Ee][Mm][Aa][Ii][Ll]:*) genre=email valeur=${element#*:} ;;
		*:*) refus "SAN « $element » : seuls DNS:, IP: et email: sont acceptés" ;;
		*)
			# Sans préfixe : des chiffres et des points, c'est une adresse IP ; sinon, un nom.
			if [[ $element =~ ^[0-9.]+$ ]]; then genre=IP; else genre=DNS; fi
			valeur=$element
			;;
		esac
		valeur=${valeur,,}
		case "$genre" in
		DNS)
			nom_dns_valide "$valeur" || refus "SAN « $valeur » n'est pas un nom de machine complet (ex. : web.$PKI_NOM.$PKI_DOMAINE)"
			dans_l_espace "$valeur" || refus "SAN « $valeur » : hors de l'espace de ta PKI (${ESPACES_DNS[*]})"
			if [[ $valeur == \*.* ]] && [ "${TYPE_SAN[$type]}" != requis ]; then
				refus "SAN « $valeur » : un nom en *. n'a de sens que pour un serveur"
			fi
			;;
		IP)
			ip_privee "$valeur" || refus "SAN « $valeur » : seulement une IPv4 privée (10/8, 172.16/12, 192.168/16) ou 127/8"
			;;
		email)
			email_valide "$valeur" || refus "SAN « $valeur » : une adresse en @${DOMAINES_EMAIL[0]} ou en @${DOMAINES_EMAIL[1]}"
			;;
		esac
		case " ${sortie[*]} " in *" $genre:$valeur "*) continue ;; esac
		sortie+=("$genre:$valeur")
	done
	local IFS=,
	printf '%s' "${sortie[*]}" | sed 's/,/, /g'
}

verifier_duree() {
	[[ $1 =~ ^[0-9]{1,3}$ ]] && [ "$1" -ge 1 ] && [ "$1" -le "$DUREE_MAX" ] ||
		refus "durée « $1 » : un nombre de jours, de 1 à $DUREE_MAX (macOS refuse tout certificat serveur de plus de 825 jours ; le public est à 200 jours en 2026, 47 en 2029)"
}

verifier_trace() { # --par et --trace : qui a demandé, depuis quel build. Jamais vides, jamais exotiques.
	[[ $1 =~ ^[A-Za-z0-9._@#-]{1,128}$ ]] || refus "« $1 » : des lettres, des chiffres, et . _ @ # -"
}

# --------------------------------------------------------------- lire la PKI
lire_info() { # lire_info FICHIER CLÉ
	sed -n "s/^$2=//p" "$1" 2> /dev/null | head -n 1
}

etat_serie() { # etat_serie SÉRIE : V (valide), R (révoqué) ou E (expiré), d'après index.txt
	awk -F'\t' -v s="$1" '$4 == s { print $1; exit }' "$PKI/intermediaire/index.txt"
}

certificat_valide() { # vrai si la série est valide dans la base ET pas encore expirée
	[ "$(etat_serie "$1")" = V ] && openssl x509 -checkend 0 -noout -in "$PKI/publics/certs/$1.pem" > /dev/null 2>&1
}

date_fin() { # date_fin CERTIFICAT : la date d'expiration, en secondes depuis 1970
	date -d "$(openssl x509 -enddate -noout -in "$1" | cut -d= -f2)" +%s
}

date_debut() {
	date -d "$(openssl x509 -startdate -noout -in "$1" | cut -d= -f2)" +%s
}

jour() { # jour SECONDES : 13/03/2027
	date -d "@$1" +%d/%m/%Y
}

# --------------------------------------------------------------- la CRL
# Régénérée à chaque révocation, et chaque nuit (pki-renouveler) : une CRL a une date de fin, elle aussi.
publier_crl() {
	openssl ca -config "$PKI/intermediaire/openssl.cnf" -gencrl -out "$PKI/intermediaire/intermediaire.crl" 2> "$PKI/.travail/crl.log" ||
		{
			cat "$PKI/.travail/crl.log" >&2
			erreur "la CRL n'a pas pu être générée"
		}
	install -m 644 "$PKI/intermediaire/intermediaire.crl" "$PKI/publics/intermediaire.crl"
	# crl.pem : les deux CRL (intermédiaire et racine). curl --crlfile et nginx (ssl_crl) vérifient toute
	# la chaîne : sans la CRL de la racine, ils refusent tout.
	cat "$PKI/publics/intermediaire.crl" "$PKI/publics/racine.crl" > "$PKI/publics/crl.pem.nouveau"
	mv -f "$PKI/publics/crl.pem.nouveau" "$PKI/publics/crl.pem"
	chmod 644 "$PKI/publics/crl.pem"
}

# --------------------------------------------------------------- révoquer
revoquer_serie() { # revoquer_serie SÉRIE RAISON : révoque, republie la CRL, range le dossier
	local serie=$1 raison=$2 cn dossier
	openssl ca -config "$PKI/intermediaire/openssl.cnf" -revoke "$PKI/publics/certs/$serie.pem" \
		-crl_reason "$raison" 2> "$PKI/.travail/revocation.log" ||
		{
			cat "$PKI/.travail/revocation.log" >&2
			erreur "openssl ca n'a pas pu révoquer la série $serie"
		}
	publier_crl
	# Le dossier du certificat (s'il est encore le certificat en service de ce nom) part dans revoques/.
	# On garde tout, clé comprise : l'audit, et pour un certificat de chiffrement, de quoi relire l'ancien.
	for dossier in "$PKI"/emis/*/; do
		[ -f "$dossier/infos" ] || continue
		[ "$(lire_info "$dossier/infos" serie)" = "$serie" ] || continue
		cn=$(basename "$dossier")
		printf 'revoque_le=%s\nraison=%s\n' "$(date --iso-8601=seconds)" "$raison" >> "$dossier/infos"
		mv "$dossier" "$PKI/revoques/$cn-$serie"
	done
}

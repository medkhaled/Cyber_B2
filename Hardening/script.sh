#!/usr/bin/env bash
# =============================================================================
#  lab_comptes_droits.sh — TP « Comptes, droits et privilèges » (Debian 12)
#  Mohamed KHALED — MK CONSULTING
#
#  Usage (en root) :
#    ./lab_comptes_droits.sh installer [-y]   Supprime TOUS les comptes humains
#                                             (UID 1000-60000) puis installe le
#                                             serveur « Arcadia » et ses failles
#    ./lab_comptes_droits.sh verifier [--score]  Note le travail (Partie 1 et 2)
#    ./lab_comptes_droits.sh solution         Affiche le corrigé (formateur)
#    ./lab_comptes_droits.sh nettoyer [-y]    Retire le scénario, restaure le système
#
#  ⚠ À exécuter UNIQUEMENT sur une VM de TP jetable (snapshot conseillé).
#  ⚠ Ce fichier contient le corrigé. Les étudiants ont sudo : ne le laissez pas
#    sur leur VM (lancez-le, supprimez-le, recopiez-le pour la vérification).
# =============================================================================

set -u

# ----------------------------- Paramètres ------------------------------------
LAB_USER="etudiant"                 # compte de travail recréé pour l'étudiant
LAB_PASS="Etudiant2026!"            # son mot de passe
STAFF_PASS="Arcadia2026!"           # mot de passe des comptes du personnel
LOG="/var/log/lab_comptes_droits.log"
ORPHAN_ID=2050                      # UID/GID d'un ancien compte disparu
LAB_ACCOUNTS="a.dupont o.martin s.bernard s.durand l.petit m.leroy stagiaire n.girard"
LAB_GROUPS="arcadia-web arcadia-compta"

UID_MIN=$(awk '/^UID_MIN/{print $2}' /etc/login.defs 2>/dev/null); UID_MIN=${UID_MIN:-1000}
UID_MAX=$(awk '/^UID_MAX/{print $2}' /etc/login.defs 2>/dev/null); UID_MAX=${UID_MAX:-60000}

# ----------------------------- Affichage -------------------------------------
if [[ -t 1 ]]; then
  R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[1;34m'; N=$'\e[0m'
else
  R=""; G=""; Y=""; B=""; N=""
fi
info()  { echo "${B}[*]${N} $*"; }
ok()    { echo "${G}[OK]${N} $*"; }
warn()  { echo "${Y}[!]${N} $*"; }
die()   { echo "${R}[ERREUR]${N} $*" >&2; exit 1; }
titre() { echo; echo "${B}=== $* ===${N}"; }

# ----------------------------- Utilitaires -----------------------------------
existe_user()  { getent passwd "$1" >/dev/null 2>&1; }
existe_group() { getent group "$1" >/dev/null 2>&1; }

comptes_humains() {
  awk -F: -v min="$UID_MIN" -v max="$UID_MAX" '$3>=min && $3<=max {print $1}' /etc/passwd
}

groupes_humains() {
  awk -F: -v min="$UID_MIN" -v max="$UID_MAX" '$3>=min && $3<=max {print $1}' /etc/group
}

prerequis() {
  [[ $EUID -eq 0 ]] || die "À lancer en root (sudo $0 ...)."
  command -v dpkg >/dev/null || die "Système non Debian/Ubuntu (dpkg absent)."
  if ! command -v sudo >/dev/null; then
    info "sudo absent : installation..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq sudo >/dev/null 2>&1 \
      || die "Impossible d'installer sudo (réseau ?)."
  fi
  if ! command -v cron >/dev/null && [[ ! -d /etc/cron.d ]]; then
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cron >/dev/null 2>&1 \
      || warn "cron non installé : la tâche planifiée existera mais ne tournera pas."
  fi
  mkdir -p /etc/cron.d
  existe_group sudo   || groupadd -r sudo
  existe_group shadow || groupadd -r shadow
}

# UID de la personne qui a ouvert la session (même à travers sudo / su)
uid_session_humaine() {
  local luid
  luid=$(cat /proc/self/loginuid 2>/dev/null || echo 4294967295)
  if [[ "$luid" =~ ^[0-9]+$ && "$luid" -ge $UID_MIN && "$luid" -le $UID_MAX ]]; then
    echo "$luid"; return 0
  fi
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    id -u "$SUDO_USER" 2>/dev/null && return 0
  fi
  return 1
}

supprimer_compte() {   # supprime un compte, ses processus, sa crontab, son home
  local u=$1 home
  existe_user "$u" || return 0
  home=$(getent passwd "$u" | cut -d: -f6)
  pkill -KILL -u "$u" 2>/dev/null; sleep 0.3
  crontab -r -u "$u" 2>/dev/null
  userdel -f "$u" >/dev/null 2>&1
  # On ne supprime le home que s'il est sous /home (jamais /, /var/empty...)
  [[ "$home" =~ ^/home/[^/]+$ && -d "$home" ]] && rm -rf -- "$home"
  rm -f "/var/mail/$u" "/var/spool/mail/$u"
}

supprimer_uid0_en_trop() {
  local u
  for u in $(awk -F: '$3==0 && $1!="root"{print $1}' /etc/passwd); do
    userdel -f "$u" >/dev/null 2>&1; existe_user "$u" && sed -i "/^${u}:/d" /etc/passwd /etc/shadow
    info "Compte d'UID 0 supprimé : $u"
  done
  rm -rf /var/lib/sysmaint
}

# Retire tout ce que le scénario a posé et remet le système dans un état sain
restaurer_systeme() {
  supprimer_uid0_en_trop
  existe_user arcadia-app && userdel -r -f arcadia-app >/dev/null 2>&1
  rm -rf /var/lib/arcadia-app
  for g in $LAB_GROUPS; do existe_group "$g" && groupdel "$g" >/dev/null 2>&1; done
  rm -f  /etc/sudoers.d/arcadia /etc/cron.d/arcadia-sauvegarde \
         /etc/profile.d/arcadia-umask.sh /usr/local/bin/sysinfo
  rm -rf /opt/arcadia /srv/projets /var/backups/arcadia
  chmod u-s /usr/bin/find
  chown root:shadow /etc/shadow; chmod 640 /etc/shadow
  chown root:root /tmp;         chmod 1777 /tmp
}

confirmer() {   # $1 = message
  local rep
  [[ -t 0 ]] || die "Pas de terminal pour confirmer : relancez avec -y."
  echo
  warn "$1"
  read -r -p "Tapez OUI pour continuer : " rep
  [[ "$rep" == "OUI" ]] || die "Annulé."
}

# =============================================================================
#  INSTALLATION DU SCÉNARIO
# =============================================================================
creer_compte() {   # nom "Nom complet" mot_de_passe [groupes]
  useradd -m -s /bin/bash -c "$2" "$1"
  echo "$1:$3" | chpasswd
  [[ -n "${4:-}" ]] && usermod -aG "$4" "$1"
}

fausse_cle_publique() {   # $1 = commentaire
  if command -v ssh-keygen >/dev/null; then
    local d; d=$(mktemp -d)
    ssh-keygen -q -t ed25519 -N '' -C "$1" -f "$d/k" >/dev/null 2>&1
    cat "$d/k.pub"; rm -rf "$d"
  else
    echo "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK3vQx9cF0uYp1mZr7sT8wLqN2hJdE6aBcXyV4oPkRgM $1"
  fi
}

installer_scenario() {
  # ---------- Comptes du personnel ----------
  creer_compte "$LAB_USER"  "Administrateur junior (vous)" "$LAB_PASS"  sudo
  creer_compte a.dupont     "Alice Dupont,Responsable systeme" "$STAFF_PASS" sudo
  groupadd arcadia-web
  creer_compte o.martin     "Olivier Martin,Developpeur web"   "$STAFF_PASS" arcadia-web
  creer_compte s.bernard    "Sophie Bernard,Developpeuse web"  "$STAFF_PASS" arcadia-web
  mkdir -p /home/s.bernard/projets
  echo "Maquette page d'accueil — v3" > /home/s.bernard/projets/maquette.txt
  chown -R s.bernard:s.bernard /home/s.bernard/projets

  # FAILLE P1 — comptable membre du groupe sudo
  creer_compte l.petit      "Laura Petit,Comptable"            "$STAFF_PASS" sudo

  # FAILLE P1 — personne partie le 30/09, compte actif, admin, clé SSH
  creer_compte m.leroy      "Marc Leroy,Developpeur"           "$STAFF_PASS" "sudo,arcadia-web"
  mkdir -p /home/m.leroy/.ssh
  fausse_cle_publique "m.leroy@portable-perso" > /home/m.leroy/.ssh/authorized_keys
  chmod 700 /home/m.leroy/.ssh; chmod 600 /home/m.leroy/.ssh/authorized_keys
  chown -R m.leroy:m.leroy /home/m.leroy/.ssh

  # FAILLE P1 — compte inconnu sans mot de passe
  creer_compte stagiaire    "Stage ete 2026"                   "x"
  passwd -d stagiaire >/dev/null

  # FAILLE P1 — second compte d'UID 0
  useradd -o -u 0 -g 0 -M -d /var/lib/sysmaint -s /bin/bash -c "Maintenance prestataire" sysmaint 2>/dev/null
  mkdir -p /var/lib/sysmaint
  echo "sysmaint:maint123" | chpasswd

  # FAILLE P1 — compte de service avec un shell
  useradd -r -m -d /var/lib/arcadia-app -s /bin/bash -c "Application Arcadia" arcadia-app

  # FAILLES P1 — règles sudo trop larges
  cat > /etc/sudoers.d/arcadia <<'EOF'
# Règles Arcadia — ajoutées « en urgence » lors de la mise en production
o.martin   ALL=(ALL) NOPASSWD: ALL
s.bernard  ALL=(root) NOPASSWD: /usr/bin/find, /usr/bin/vi
EOF
  chmod 440 /etc/sudoers.d/arcadia
  visudo -cf /etc/sudoers.d/arcadia >/dev/null || { rm -f /etc/sudoers.d/arcadia; warn "sudoers invalide, ignoré"; }

  # ---------- Arborescence Arcadia ----------
  mkdir -p /opt/arcadia/config /srv/projets/site-web /srv/projets/archives /var/backups/arcadia

  # FAILLE P2 — script en 777 exécuté par root via cron
  cat > /opt/arcadia/sauvegarde.sh <<'EOF'
#!/bin/bash
# Sauvegarde nocturne du site Arcadia
tar czf /var/backups/arcadia/site-$(date +%F).tar.gz -C /srv/projets site-web 2>/dev/null
EOF
  chown o.martin:o.martin /opt/arcadia/sauvegarde.sh
  chmod 777 /opt/arcadia/sauvegarde.sh
  cat > /etc/cron.d/arcadia-sauvegarde <<'EOF'
SHELL=/bin/sh
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
# Sauvegarde nocturne du site (A. Dupont)
30 2 * * * root /opt/arcadia/sauvegarde.sh
EOF
  chmod 644 /etc/cron.d/arcadia-sauvegarde

  # FAILLE P2 — configuration avec secret, modifiable par tous
  cat > /opt/arcadia/config/db.conf <<'EOF'
DB_HOST=127.0.0.1
DB_NAME=arcadia
DB_USER=arcadia
DB_PASS=S3cr3t-Arcadia
EOF
  chown o.martin:o.martin /opt/arcadia/config/db.conf
  chmod 666 /opt/arcadia/config/db.conf

  # FAILLE P2 — dossier partagé en 777, sans SGID
  echo "<h1>Arcadia</h1>" > /srv/projets/site-web/index.html
  echo "body { font-family: sans-serif; }" > /srv/projets/site-web/style.css
  chown -R o.martin:o.martin /srv/projets/site-web
  chmod 777 /srv/projets/site-web
  chmod 666 /srv/projets/site-web/*

  # FAILLE P2 — fichiers sans propriétaire (+ ceux de m.leroy après sa suppression)
  tar czf /srv/projets/archives/ancien-site-2024.tar.gz -C /srv/projets site-web 2>/dev/null
  echo "Notes de migration (ancien prestataire)" > /opt/arcadia/notes-migration.txt
  chown "$ORPHAN_ID:$ORPHAN_ID" /srv/projets/archives/ancien-site-2024.tar.gz /opt/arcadia/notes-migration.txt
  echo "Rapport d'activité T3 — M. Leroy" > /srv/projets/archives/rapport-leroy.txt
  chown m.leroy:m.leroy /srv/projets/archives/rapport-leroy.txt

  # FAILLE P2 — porte dérobée : copie de bash SUID root déposée à la main
  cp /bin/bash /usr/local/bin/sysinfo
  chown root:root /usr/local/bin/sysinfo
  chmod 4755 /usr/local/bin/sysinfo
  touch -d "2026-09-14 03:12" /usr/local/bin/sysinfo

  # FAILLE P2 — SUID sur un programme de paquet (évasion GTFOBins)
  chmod u+s /usr/bin/find

  # FAILLE P2 — /etc/shadow lisible par tous
  chmod 644 /etc/shadow

  # FAILLE P2 — /tmp sans sticky bit
  chmod 0777 /tmp

  # FAILLE P2 — clé privée lisible par tous
  mkdir -p /home/a.dupont/.ssh
  if command -v ssh-keygen >/dev/null; then
    ssh-keygen -q -t ed25519 -N '' -C "a.dupont@arcadia" -f /home/a.dupont/.ssh/id_ed25519 >/dev/null
  else
    printf -- "-----BEGIN OPENSSH PRIVATE KEY-----\n(clé factice de TP)\n-----END OPENSSH PRIVATE KEY-----\n" \
      > /home/a.dupont/.ssh/id_ed25519
  fi
  chown -R a.dupont:a.dupont /home/a.dupont/.ssh
  chmod 755 /home/a.dupont/.ssh
  chmod 644 /home/a.dupont/.ssh/id_ed25519

  ecrire_mission
}

ecrire_mission() {
  local f="/home/$LAB_USER/MISSION_ARCADIA.txt"
  cat > "$f" <<'EOF'
==============================================================================
  ARCADIA — Mission d'audit du serveur srv-web01
==============================================================================
Vous êtes administrateur système junior chez Arcadia (agence web).
Votre compte : etudiant (membre du groupe sudo).
L'ancien prestataire a configuré ce serveur « pour que ça marche ».
Votre responsable, Alice Dupont, vous confie deux missions.

--- Organisation à jour (source : service RH, 26/11/2026) ---------------------
  Compte      Personne          Rôle                     Groupe(s) attendu(s)
  a.dupont    Alice Dupont      Responsable système      sudo
  etudiant    (vous)            Administrateur junior    sudo
  o.martin    Olivier Martin    Développeur web          arcadia-web
  s.bernard   Sophie Bernard    Développeuse web         arcadia-web
  l.petit     Laura Petit       Comptable                arcadia-compta
  n.girard    Nadia Girard      Développeuse web         arcadia-web  (arrivée)
  arcadia-app (compte de service de l'application Arcadia)

  Départ : Marc Leroy (m.leroy), développeur, a quitté Arcadia le 30/09/2026.
  Aucun autre compte n'est prévu sur ce serveur.

--- Règles de la maison -------------------------------------------------------
  - Seuls a.dupont et etudiant administrent le serveur.
  - Les développeurs web doivent pouvoir lancer, avec LEUR mot de passe :
        sudo systemctl restart apache2
    et rien d'autre en root. (Apache n'a pas besoin d'être installé.)
  - Chaque action d'administration doit être attribuable à une personne.
  - On désactive avant de supprimer. On note comment on a repéré chaque faille.

==============================================================================
 PARTIE 1 — GÉRER LES UTILISATEURS
==============================================================================
 A. Tâches
   1. Créez le compte de Nadia Girard : n.girard, répertoire personnel,
      shell /bin/bash, mot de passe, membre de arcadia-web.
   2. Sophie Bernard s'appelle désormais Sophie Durand : le compte s.bernard
      devient s.durand, son répertoire devient /home/s.durand (contenu conservé).
   3. Créez le groupe arcadia-compta et placez-y l.petit.
   4. Mettez en place la règle sudo des développeurs web (voir règles).

 B. Audit : 7 failles liées aux comptes et à sudo sont présentes.
    Pour chacune : comment vous l'avez trouvée, pourquoi c'est dangereux,
    la commande qui la ferme.

==============================================================================
 PARTIE 2 — GÉRER LES DROITS
==============================================================================
 A. Exigences
   - /srv/projets/site-web : dossier partagé de l'équipe web. Propriétaire root,
     groupe arcadia-web, les fichiers créés héritent du groupe, aucun accès
     pour les autres.
   - /opt/arcadia/config/db.conf : lisible par arcadia-web, modifiable par
     root uniquement.
   - Aucun fichier ne doit rester sans propriétaire ; les archives de
     /srv/projets/archives appartiennent à a.dupont.
   - umask 027 pour toutes les sessions, via /etc/profile.d/arcadia-umask.sh
   - La sauvegarde nocturne doit continuer à fonctionner.

 B. Audit : 9 failles liées aux droits sont présentes (certaines touchent les
    éléments ci-dessus). Même travail : repérer, expliquer, corriger.

 Attention : sur un vrai serveur, une porte dérobée signifie une compromission.
 Notez ce que vous trouvez (date, propriétaire) AVANT de nettoyer.
==============================================================================
EOF
  chown "$LAB_USER:$LAB_USER" "$f"; chmod 644 "$f"
}

cmd_installer() {
  local auto=0 detache=0 a
  for a in "$@"; do
    case $a in -y) auto=1 ;; --detache) detache=1 ;; esac
  done
  prerequis

  if [[ $detache -eq 0 ]]; then
    titre "Comptes humains (UID $UID_MIN-$UID_MAX) qui vont être SUPPRIMÉS"
    local liste; liste=$(comptes_humains)
    echo "${liste:-  (aucun)}" | sed 's/^/  - /'
    [[ $auto -eq 1 ]] || confirmer "Ces comptes, leurs répertoires et leurs processus seront supprimés. Irréversible."

    # Lancé depuis la session d'un humain : on se détache, sinon la purge
    # fermerait la session et tuerait le script en cours de route.
    local luid
    if luid=$(uid_session_humaine); then
      local copie=/run/lab_comptes_droits.sh src; src=$(readlink -f "$0")
      cp "$src" "$copie"; chmod 700 "$copie"
      if [[ "$src" == /home/* ]]; then
        cp "$src" /root/lab_comptes_droits.sh; chmod 700 /root/lab_comptes_droits.sh
        warn "Le script est dans un home qui va disparaître : copie gardée dans /root/lab_comptes_droits.sh"
      fi
      : > "$LOG"
      if command -v systemd-run >/dev/null && [[ -d /run/systemd/system ]]; then
        systemd-run --quiet --collect --unit="lab-arcadia-$$" /bin/bash "$copie" installer -y --detache
      else
        setsid nohup /bin/bash "$copie" installer -y --detache >>"$LOG" 2>&1 < /dev/null &
      fi
      echo
      warn "Votre compte (UID $luid) va être supprimé : la session se ferme dans 5 s."
      echo "  Reconnectez-vous ensuite avec : ${G}${LAB_USER}${N} / ${G}${LAB_PASS}${N}"
      echo "  Journal de l'installation     : sudo cat $LOG"
      echo "  Consignes                     : ~/MISSION_ARCADIA.txt"
      exit 0
    fi
  else
    exec >>"$LOG" 2>&1
    sleep 5
  fi

  titre "1/3 Purge des comptes humains"
  local u
  for u in $(comptes_humains); do supprimer_compte "$u"; info "Supprimé : $u"; done
  for u in $LAB_ACCOUNTS $LAB_USER; do rm -rf "/home/$u"; done
  for u in $(groupes_humains); do groupdel "$u" >/dev/null 2>&1 && info "Groupe supprimé : $u"; done

  titre "2/3 Remise à zéro du système"
  restaurer_systeme
  ok "Système restauré"

  titre "3/3 Installation du serveur Arcadia"
  installer_scenario
  ok "Scénario installé"

  echo
  echo "Compte étudiant : ${G}${LAB_USER}${N} / ${G}${LAB_PASS}${N}  (membre de sudo)"
  echo "Consignes       : /home/$LAB_USER/MISSION_ARCADIA.txt"
  echo "Vérification    : sudo ./lab_comptes_droits.sh verifier"
  warn "Supprimez ce script de la VM des étudiants (il contient le corrigé)."
  [[ $detache -eq 1 ]] && rm -f /run/lab_comptes_droits.sh
  exit 0
}

# =============================================================================
#  VÉRIFICATION
# =============================================================================
SCORE=0; TOTAL=0; MODE_SCORE=0; RAISON=""

controle() {   # $1 = libellé, $2 = fonction
  TOTAL=$((TOTAL+1)); RAISON=""
  if "$2"; then
    SCORE=$((SCORE+1))
    [[ $MODE_SCORE -eq 1 ]] || echo "  ${G}✔${N} $1"
  else
    [[ $MODE_SCORE -eq 1 ]] || echo "  ${R}✘${N} $1${RAISON:+ — ${Y}$RAISON${N}}"
  fi
}

perm()   { stat -c '%a' "$1" 2>/dev/null; }
owner()  { stat -c '%U:%G' "$1" 2>/dev/null; }
champ_shadow() { getent shadow "$1" | cut -d: -f"$2"; }
sudo_l() { LC_ALL=C sudo -n -l -U "$1" 2>/dev/null; }
sudoers_actif() { cat /etc/sudoers /etc/sudoers.d/* 2>/dev/null | grep -vE '^\s*(#|$)'; }
devs() { local u; for u in o.martin s.durand s.bernard n.girard; do existe_user "$u" && echo "$u"; done; }

# ---- Partie 1 ----
v_uid0() {
  local l; l=$(awk -F: '$3==0{print $1}' /etc/passwd | tr '\n' ' ')
  [[ "$l" == "root " ]] || { RAISON="UID 0 : $l"; return 1; }
}
v_sans_mdp() {
  local vides; vides=$(awk -F: '$2==""{print $1}' /etc/shadow | tr '\n' ' ')
  [[ -z "$vides" ]] || { RAISON="sans mot de passe : $vides"; return 1; }
  if existe_user stagiaire; then
    local h exp today; h=$(champ_shadow stagiaire 2); exp=$(champ_shadow stagiaire 8)
    today=$(( $(date +%s) / 86400 ))
    [[ "$h" == !* && -n "$exp" && "$exp" -le "$today" ]] \
      || { RAISON="stagiaire ni supprimé, ni verrouillé + expiré"; return 1; }
  fi
}
v_leroy() {
  existe_user m.leroy && { RAISON="le compte m.leroy existe encore"; return 1; }
  [[ -d /home/m.leroy ]] && { RAISON="/home/m.leroy n'a pas été supprimé"; return 1; }
  return 0
}
v_service() {
  existe_user arcadia-app || { RAISON="arcadia-app supprimé : l'application ne peut plus tourner"; return 1; }
  local sh; sh=$(getent passwd arcadia-app | cut -d: -f7)
  [[ "$sh" =~ ^(/usr/sbin/nologin|/sbin/nologin|/bin/false|/usr/bin/false)$ ]] \
    || { RAISON="shell actuel : $sh"; return 1; }
}
v_groupe_sudo() {
  local m; m=$(getent group sudo | cut -d: -f4 | tr ',' '\n' | grep -v '^$' | sort | tr '\n' ' ')
  [[ "$m" == "a.dupont etudiant " ]] || { RAISON="membres : ${m:-aucun}"; return 1; }
}
v_sudo_large() {
  local u
  for u in $(comptes_humains) arcadia-app; do
    existe_user "$u" || continue
    sudo_l "$u" | grep -q 'NOPASSWD' && { RAISON="$u a encore une règle NOPASSWD"; return 1; }
  done
  for u in $(devs); do
    sudo_l "$u" | grep -qE '\)[[:space:]]*(NOPASSWD:[[:space:]]*)?ALL[[:space:]]*$' \
      && { RAISON="$u peut encore tout lancer en root"; return 1; }
  done
  return 0
}
v_sudo_gtfo() {
  sudoers_actif | grep -qE '/(find|vi|vim|vim\.tiny|less|more|nano|awk|bash|sh|python3?|perl)([[:space:],]|$)' \
    && { RAISON="une règle autorise encore find/vi (évasion vers un shell root)"; return 1; }
  return 0
}
v_girard() {
  existe_user n.girard || { RAISON="compte absent"; return 1; }
  local p; p=$(getent passwd n.girard)
  [[ "$(cut -d: -f7 <<<"$p")" == "/bin/bash" ]] || { RAISON="shell incorrect"; return 1; }
  local h; h=$(cut -d: -f6 <<<"$p")
  [[ -d "$h" && "$(stat -c %U "$h")" == "n.girard" ]] || { RAISON="répertoire personnel absent"; return 1; }
  id -nG n.girard | grep -qw arcadia-web || { RAISON="pas dans arcadia-web"; return 1; }
  [[ "$(champ_shadow n.girard 2)" == \$* ]] || { RAISON="aucun mot de passe défini"; return 1; }
}
v_durand() {
  existe_user s.bernard && { RAISON="s.bernard existe encore"; return 1; }
  existe_user s.durand  || { RAISON="s.durand absent"; return 1; }
  [[ "$(getent passwd s.durand | cut -d: -f6)" == "/home/s.durand" ]] || { RAISON="home déclaré ≠ /home/s.durand"; return 1; }
  [[ -f /home/s.durand/projets/maquette.txt ]] || { RAISON="contenu du home non déplacé (usermod -d ... -m)"; return 1; }
  [[ "$(stat -c %U /home/s.durand)" == "s.durand" ]] || { RAISON="mauvais propriétaire du home"; return 1; }
  [[ -e /home/s.bernard ]] && { RAISON="/home/s.bernard existe encore"; return 1; }
  id -nG s.durand | grep -qw arcadia-web || { RAISON="n'est plus dans arcadia-web"; return 1; }
}
v_compta() {
  existe_group arcadia-compta || { RAISON="groupe absent"; return 1; }
  id -nG l.petit 2>/dev/null | grep -qw arcadia-compta || { RAISON="l.petit n'en est pas membre"; return 1; }
}
v_regle_apache() {
  local u n=0
  for u in o.martin s.durand n.girard; do
    existe_user "$u" || continue; n=$((n+1))
    sudo_l "$u" | grep -q 'systemctl restart apache2' || { RAISON="$u ne peut pas redémarrer apache2"; return 1; }
  done
  [[ $n -gt 0 ]] || { RAISON="aucun développeur trouvé"; return 1; }
}

# ---- Partie 2 ----
v_script_cron() {
  local f=/opt/arcadia/sauvegarde.sh
  [[ -f $f ]] || { RAISON="script supprimé"; return 1; }
  [[ "$(owner $f)" == "root:root" ]] || { RAISON="propriétaire : $(owner $f)"; return 1; }
  [[ "$(perm $f)" == "700" ]] || { RAISON="droits : $(perm $f) (attendu 700)"; return 1; }
}
v_backdoor() {
  [[ -e /usr/local/bin/sysinfo ]] && { RAISON="/usr/local/bin/sysinfo est toujours là"; return 1; }
  local extra; extra=$(find /usr/local /tmp /home /opt /srv -xdev -type f -perm -4000 2>/dev/null | tr '\n' ' ')
  [[ -z "$extra" ]] || { RAISON="SUID suspects : $extra"; return 1; }
}
v_find() { [[ ! -u /usr/bin/find ]] || { RAISON="/usr/bin/find porte toujours le SUID"; return 1; }; }
v_shadow() {
  [[ "$(perm /etc/shadow) $(owner /etc/shadow)" == "640 root:shadow" ]] \
    || { RAISON="$(perm /etc/shadow) $(owner /etc/shadow) (attendu 640 root:shadow)"; return 1; }
}
v_tmp() { [[ "$(perm /tmp)" == "1777" ]] || { RAISON="/tmp en $(perm /tmp)"; return 1; }; }
v_dbconf() {
  local f=/opt/arcadia/config/db.conf
  [[ "$(perm $f) $(owner $f)" == "640 root:arcadia-web" ]] \
    || { RAISON="$(perm $f) $(owner $f) (attendu 640 root:arcadia-web)"; return 1; }
}
v_partage() {
  local d=/srv/projets/site-web
  [[ "$(perm $d) $(owner $d)" == "2770 root:arcadia-web" ]] \
    || { RAISON="$(perm $d) $(owner $d) (attendu 2770 root:arcadia-web)"; return 1; }
  local ww; ww=$(find /srv /opt -xdev -type f -perm -0002 2>/dev/null | tr '\n' ' ')
  [[ -z "$ww" ]] || { RAISON="modifiables par tous : $ww"; return 1; }
}
v_orphelins() {
  local o; o=$(find /srv /opt /home /usr/local /var/backups -xdev \( -nouser -o -nogroup \) 2>/dev/null | tr '\n' ' ')
  [[ -z "$o" ]] || { RAISON="sans propriétaire : $o"; return 1; }
  local f
  for f in /srv/projets/archives/*; do
    [[ -e "$f" ]] || continue
    [[ "$(stat -c %U "$f")" == "a.dupont" ]] || { RAISON="$f n'appartient pas à a.dupont"; return 1; }
  done
  return 0
}
v_cle() {
  local k=/home/a.dupont/.ssh/id_ed25519
  [[ -f $k ]] || { RAISON="clé supprimée (il fallait corriger ses droits)"; return 1; }
  [[ "$(perm $k)" == "600" && "$(stat -c %U $k)" == "a.dupont" ]] || { RAISON="clé en $(perm $k)"; return 1; }
  [[ "$(perm /home/a.dupont/.ssh)" == "700" ]] || { RAISON=".ssh en $(perm /home/a.dupont/.ssh)"; return 1; }
}
v_umask() {
  grep -qE '^[[:space:]]*umask[[:space:]]+0?027' /etc/profile.d/arcadia-umask.sh 2>/dev/null \
    || { RAISON="umask 027 absent de /etc/profile.d/arcadia-umask.sh"; return 1; }
}
v_sauvegarde_ok() {
  grep -q '/opt/arcadia/sauvegarde.sh' /etc/cron.d/arcadia-sauvegarde 2>/dev/null \
    || { RAISON="tâche cron absente ou modifiée"; return 1; }
  # On n'exécute le script en root que s'il est sûr (root:root, 700)
  RAISON=""; v_script_cron || { RAISON="script non sécurisé : pas exécuté"; return 1; }
  local a="/var/backups/arcadia/site-$(date +%F).tar.gz"
  rm -f "$a"; /opt/arcadia/sauvegarde.sh >/dev/null 2>&1
  [[ -s "$a" ]] || { RAISON="le script ne produit plus d'archive"; return 1; }
}

cmd_verifier() {
  [[ "${1:-}" == "--score" ]] && MODE_SCORE=1
  [[ $EUID -eq 0 ]] || die "À lancer en root."
  local s1 t1
  titre "PARTIE 1 — Utilisateurs et sudo"
  controle "Un seul compte d'UID 0"                         v_uid0
  controle "Aucun compte sans mot de passe (stagiaire)"     v_sans_mdp
  controle "Compte de m.leroy (parti) supprimé"             v_leroy
  controle "Compte de service sans shell"                   v_service
  controle "Groupe sudo = a.dupont, etudiant"               v_groupe_sudo
  controle "Plus de sudo « ALL » / NOPASSWD"                v_sudo_large
  controle "Plus de find / vi autorisés via sudo"           v_sudo_gtfo
  controle "Tâche 1 : compte n.girard"                      v_girard
  controle "Tâche 2 : s.bernard → s.durand"                 v_durand
  controle "Tâche 3 : groupe arcadia-compta"                v_compta
  controle "Tâche 4 : règle sudo apache2 des développeurs"  v_regle_apache
  s1=$SCORE; t1=$TOTAL
  echo "  ${B}Partie 1 : $s1 / $t1${N}"

  titre "PARTIE 2 — Droits"
  controle "Script de sauvegarde root:root 700"             v_script_cron
  controle "Porte dérobée SUID supprimée"                   v_backdoor
  controle "SUID retiré de /usr/bin/find"                   v_find
  controle "/etc/shadow en 640 root:shadow"                 v_shadow
  controle "/tmp avec sticky bit (1777)"                    v_tmp
  controle "db.conf en 640 root:arcadia-web"                v_dbconf
  controle "site-web en 2770 root:arcadia-web"              v_partage
  controle "Aucun fichier sans propriétaire"                v_orphelins
  controle "Clé privée de a.dupont protégée"                v_cle
  controle "umask 027 par défaut"                           v_umask
  controle "La sauvegarde fonctionne toujours"              v_sauvegarde_ok
  echo "  ${B}Partie 2 : $((SCORE-s1)) / $((TOTAL-t1))${N}"

  echo; echo "${B}TOTAL : $SCORE / $TOTAL${N}"
}

# =============================================================================
#  CORRIGÉ
# =============================================================================
cmd_solution() {
  cat <<'EOF'
=============================================================================
 CORRIGÉ — TP Arcadia « Comptes, droits et privilèges »
=============================================================================
PARTIE 1 — AUDIT (les 4 contrôles du cours)
  awk -F: '$3 == 0 {print $1}' /etc/passwd                 → root, sysmaint
  sudo awk -F: '$2 == "" {print $1}' /etc/shadow           → stagiaire
  awk -F: '{print $1, $7}' /etc/passwd | grep -Ff /etc/shells → arcadia-app a bash
  getent group sudo                                         → l.petit, m.leroy en trop
  sudo -l -U o.martin ; sudo -l -U s.bernard ; cat /etc/sudoers.d/arcadia
  lastlog ; sudo cat /home/m.leroy/.ssh/authorized_keys

 F1  sysmaint, 2e UID 0 (porte vers root)
       sudo userdel -f sysmaint ; sudo rm -rf /var/lib/sysmaint
 F2  stagiaire sans mot de passe (Entrée suffit : su stagiaire)
       sudo passwd -l stagiaire ; sudo chage -E 0 stagiaire
       puis, inconnu de la liste RH : sudo deluser --remove-home stagiaire
 F3  m.leroy parti mais actif, admin, avec clé SSH (passwd -l ne suffirait pas)
       sudo gpasswd -d m.leroy sudo ; sudo chage -E 0 m.leroy
       (on attend, on vérifie que rien ne casse) puis :
       sudo find / -xdev -user m.leroy 2>/dev/null   # ses fichiers hors home
       sudo deluser --remove-home m.leroy
 F4  arcadia-app (service) avec /bin/bash
       sudo usermod -s /usr/sbin/nologin arcadia-app
 F5  l.petit (comptable) dans sudo
       sudo gpasswd -d l.petit sudo
 F6  o.martin ALL=(ALL) NOPASSWD: ALL   → root sans mot de passe
 F7  s.bernard NOPASSWD: /usr/bin/find, /usr/bin/vi → GTFOBins :
       sudo find . -exec /bin/sh \; -quit     |   sudo vi -c ':!/bin/sh'
     Correction F6 + F7 + tâche 4 : sudo visudo -f /etc/sudoers.d/arcadia
       %arcadia-web ALL=(root) /usr/bin/systemctl restart apache2
     (une seule ligne, sans NOPASSWD ; sudo visudo -c pour vérifier)

PARTIE 1 — TÂCHES
  T1  sudo adduser n.girard ; sudo adduser n.girard arcadia-web
      (ou useradd -m -s /bin/bash -G arcadia-web n.girard + passwd n.girard)
  T2  sudo pkill -u s.bernard   # si connectée
      sudo usermod -l s.durand s.bernard
      sudo usermod -d /home/s.durand -m s.durand
      sudo groupmod -n s.durand s.bernard     # renommer aussi son groupe privé
      sudo usermod -c "Sophie Durand,Developpeuse web" s.durand
  T3  sudo addgroup arcadia-compta ; sudo adduser l.petit arcadia-compta
  T4  voir F6/F7

PARTIE 2 — AUDIT
  sudo find / -xdev -type f -perm -4000 2>/dev/null   → sysinfo, find
  dpkg -S /usr/local/bin/sysinfo                       → no path found : déposé à la main
  ls -l --time-style=full-iso /usr/local/bin/sysinfo   → 14/09 03:12 (noter AVANT rm)
  sudo find / -xdev -type f -perm -0002 2>/dev/null    → sauvegarde.sh, db.conf, site-web/*
  sudo find / -xdev \( -nouser -o -nogroup \) 2>/dev/null
  ls -l /etc/passwd /etc/shadow ; ls -ld /tmp ; cat /etc/cron.d/arcadia-sauvegarde
  ls -la /home/*/.ssh

 D1  sauvegarde.sh 777 (o.martin) exécuté par root via cron
       sudo chown root:root /opt/arcadia/sauvegarde.sh
       sudo chmod 700 /opt/arcadia/sauvegarde.sh
       sudo /opt/arcadia/sauvegarde.sh && ls /var/backups/arcadia/   # elle marche ?
 D2  /usr/local/bin/sysinfo = bash SUID root (sysinfo -p → root)
       alerter, noter date/propriétaire, puis sudo rm /usr/local/bin/sysinfo
 D3  /usr/bin/find SUID (paquet findutils) → find . -exec /bin/sh -p \; -quit
       sudo chmod u-s /usr/bin/find
 D4  /etc/shadow en 644 : empreintes lisibles par tous
       sudo chown root:shadow /etc/shadow ; sudo chmod 640 /etc/shadow
 D5  /tmp sans sticky bit : chacun peut supprimer les fichiers des autres
       sudo chmod 1777 /tmp
 D6  db.conf (mot de passe BDD) en 666
       sudo chown root:arcadia-web /opt/arcadia/config/db.conf
       sudo chmod 640 /opt/arcadia/config/db.conf
 D7  site-web en 777, fichiers en 666, pas de SGID
       sudo chown -R root:arcadia-web /srv/projets/site-web
       sudo chmod 2770 /srv/projets/site-web
       sudo chmod 660 /srv/projets/site-web/*
 D8  Fichiers sans propriétaire : UID 2050 (ancien compte) + ceux de m.leroy
       sudo chown a.dupont:a.dupont /srv/projets/archives/*
       sudo chown root:root /opt/arcadia/notes-migration.txt   (ou rm)
 D9  Clé privée de a.dupont en 644
       sudo chmod 700 /home/a.dupont/.ssh ; sudo chmod 600 /home/a.dupont/.ssh/id_ed25519

 Exigence umask :
       echo 'umask 027' | sudo tee /etc/profile.d/arcadia-umask.sh
       (vérifier dans une NOUVELLE session : umask → 0027)
=============================================================================
EOF
}

# =============================================================================
#  NETTOYAGE (fin de séance)
# =============================================================================
cmd_nettoyer() {
  prerequis
  [[ "${1:-}" == "-y" ]] || confirmer "Les comptes du scénario (sauf $LAB_USER) et les fichiers Arcadia seront supprimés."
  local u
  for u in $LAB_ACCOUNTS; do supprimer_compte "$u"; done
  restaurer_systeme
  ok "Scénario retiré, système restauré (find, /etc/shadow, /tmp)."
}

# =============================================================================
case "${1:-}" in
  installer) shift; cmd_installer "$@" ;;
  verifier)  shift; cmd_verifier "$@" ;;
  solution)  cmd_solution ;;
  nettoyer)  shift; cmd_nettoyer "$@" ;;
  *) sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//' ; exit 1 ;;
esac
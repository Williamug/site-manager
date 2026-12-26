# ---------------------------------------------------------------------------
# ssl: Let's Encrypt for public domains, a private authority for local ones
# ---------------------------------------------------------------------------
cert_days_left() {
    local end
    end=$(openssl x509 -in "$1" -noout -enddate 2>/dev/null | cut -d= -f2)
    [ -n "$end" ] || return 1
    echo $((($(date -d "$end" +%s) - $(date +%s)) / 86400))
}

# Can nginx use this site's certificate files, for every name of the site?
cert_usable() {
    local name names
    [ "$S_ssl" != none ] || return 1
    # The paths can come from a backup, and end up in the nginx configuration.
    [[ "$S_cert" =~ ^/[A-Za-z0-9._/-]+$ && "$S_key" =~ ^/[A-Za-z0-9._/-]+$ ]] || return 1
    [ -f "$S_cert" ] && [ -f "$S_key" ] && openssl x509 -in "$S_cert" -noout -checkend 0 > /dev/null 2>&1 || return 1
    [ "$(openssl x509 -in "$S_cert" -noout -pubkey 2>/dev/null)" = "$(openssl pkey -in "$S_key" -pubout 2>/dev/null)" ] || return 1
    names=" $(openssl x509 -in "$S_cert" -noout -text | grep -o 'DNS:[^, ]*' | cut -c5- | tr '\n' ' ')"
    for name in $S_DOMAIN $S_aliases; do
        case "$names" in *" $name "* | *" *.${name#*.} "*) ;; *) return 1 ;; esac
    done
}

# One local authority signs every local site, so it only has to be trusted once.
ensure_local_ca() {
    [ -f "$SSL_DIR/ca.crt" ] && [ -f "$SSL_DIR/ca.key" ] && return 0
    run mkdir -p "$SSL_DIR" || return 1
    ( umask 077 && run openssl genrsa -out "$SSL_DIR/ca.key" 2048 ) || return 1
    printf '[req]\ndistinguished_name=dn\nprompt=no\nx509_extensions=ca\n[dn]\nO=Site Manager\nCN=Site Manager Local CA %s\n[ca]\nbasicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\nsubjectKeyIdentifier=hash\n' \
        "$(hostname)" | write_file "$SSL_DIR/ca.cnf" || return 1
    run openssl req -x509 -new -sha256 -days 3650 -key "$SSL_DIR/ca.key" -config "$SSL_DIR/ca.cnf" -out "$SSL_DIR/ca.crt"
}

trust_local_ca() {
    local user home db
    run cp "$SSL_DIR/ca.crt" /usr/local/share/ca-certificates/site-manager-local-ca.crt && run update-ca-certificates || return 1
    # Chrome and Firefox keep their own list for each user.
    have certutil || apt_install libnss3-tools || return 0
    user=$(owner_user); home=$(user_home "$user")
    as_user / mkdir -p "$home/.pki/nssdb"
    [ -f "$home/.pki/nssdb/cert9.db" ] || as_user / certutil -d "sql:$home/.pki/nssdb" -N --empty-password
    for db in "$home/.pki/nssdb" "$home"/.mozilla/firefox/*/ "$home"/snap/firefox/common/.mozilla/firefox/*/; do
        [ -f "$db/cert9.db" ] && as_user / certutil -d "sql:$db" -A -t C,, -n "Site Manager Local CA" -i "$SSL_DIR/ca.crt"
    done
    return 0
}

local_certificate() {
    local base="$SSL_DIR/$S_DOMAIN" name sans="DNS:$S_DOMAIN,DNS:*.$S_DOMAIN"
    for name in $S_aliases; do sans="$sans,DNS:$name"; done
    ensure_local_ca || return 1
    ( umask 077 && run openssl genrsa -out "$base.key" 2048 ) || return 1
    printf 'basicConstraints=CA:FALSE\nkeyUsage=digitalSignature,keyEncipherment\nextendedKeyUsage=serverAuth\nsubjectAltName=%s\n' "$sans" |
        write_file "$base.ext" || return 1
    # 820 days: Apple devices refuse longer certificates.
    run openssl req -new -sha256 -key "$base.key" -subj "/CN=${S_DOMAIN:0:64}" -out "$base.csr" &&
        run openssl x509 -req -sha256 -days 820 -in "$base.csr" -CA "$SSL_DIR/ca.crt" -CAkey "$SSL_DIR/ca.key" \
            -CAcreateserial -extfile "$base.ext" -out "$base.crt" || return 1
    run rm -f "$base.csr" "$base.ext"
}

# Fetch a test file through the public address, as Let's Encrypt will.
acme_reachable() { # acme_reachable DOMAIN [curl options]
    local token="sm-$$-$RANDOM" body domain=$1
    shift
    mkdir -p "$ACME_DIR/.well-known/acme-challenge" || return 1
    echo "$token" > "$ACME_DIR/.well-known/acme-challenge/$token"
    body=$(curl -fsS -m 15 "$@" "http://$domain/.well-known/acme-challenge/$token" 2>/dev/null)
    rm -f "$ACME_DIR/.well-known/acme-challenge/$token"
    [ "$body" = "$token" ]
}

ssl_letsencrypt() {
    local email=$1 name args=()
    if [ -z "$email" ]; then
        ask "Email for Let's Encrypt (blank for none)" "$(conf email)"
        email=$REPLY
    fi
    if [ -n "$email" ]; then
        [[ "$email" =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || { err "Not a valid email address: $email"; return 1; }
        conf_set email "$email"; args+=(--email "$email")
    else
        args+=(--register-unsafely-without-email)
    fi
    need_tool certbot || return 1
    apply_site || return 1      # makes sure the challenge folder is being served
    for name in $S_DOMAIN $S_aliases; do
        hosts_remove "$name"    # a 127.0.0.1 entry would hide the public address
        args+=(-d "$name")
        if [ "$DRY" = false ] && ! acme_reachable "$name"; then
            warn "$name does not reach this server on port 80"
            hint "Point its DNS record here and open port 80 (also in your cloud provider's firewall)."
            confirm "Try anyway?" n || return 1
        fi
    done
    task "Get Let's Encrypt certificate for $S_DOMAIN" run certbot certonly --non-interactive --agree-tos \
        --webroot -w "$ACME_DIR" --cert-name "$S_DOMAIN" --expand \
        --deploy-hook "nginx -s reload" "${args[@]}" || return 1
    S_ssl=letsencrypt S_cert="$LE_DIR/$S_DOMAIN/fullchain.pem" S_key="$LE_DIR/$S_DOMAIN/privkey.pem"
}

ssl_on() { # site already loaded
    local email=${1:-}
    if is_local_domain "$S_DOMAIN"; then
        task "Create local certificate for $S_DOMAIN" local_certificate || return 1
        S_ssl=self S_cert="$SSL_DIR/$S_DOMAIN.crt" S_key="$SSL_DIR/$S_DOMAIN.key"
    else
        ssl_letsencrypt "$email" || return 1
    fi
    apply_site || return 1
    set_app_url
    ok "https://$S_DOMAIN is ready"
    [ "$S_ssl" = self ] || return 0
    if ! is_server && [ ! -f /usr/local/share/ca-certificates/site-manager-local-ca.crt ]; then
        confirm "Trust local certificates on this computer, so browsers show no warning?" y &&
            task "Trust the local certificate authority" trust_local_ca && hint "Restart your browser to pick it up."
    else
        hint "To trust it on another computer, import $SSL_DIR/ca.crt there."
    fi
    return 0
}

ssl_off() {
    local was=$S_ssl
    S_ssl=none S_cert='' S_key=''
    apply_site || return 1
    set_app_url
    case "$was" in
        self) run rm -f "$SSL_DIR/$S_DOMAIN.crt" "$SSL_DIR/$S_DOMAIN.key" "$SSL_DIR/$S_DOMAIN.conf" ;;
        letsencrypt) have certbot && task "Delete Let's Encrypt certificate" run certbot delete --non-interactive --cert-name "$S_DOMAIN" ;;
    esac
    ok "http://$S_DOMAIN now works without HTTPS"
}

ssl_status() {
    local name days
    title "Certificates"
    for name in $(list_sites); do
        load_site "$name"
        if [ "$S_ssl" = none ]; then printf '  %-32s %s\n' "$name" "no HTTPS"; continue; fi
        if ! days=$(cert_days_left "$S_cert"); then
            printf '  %-32s %s\n' "$name" "${RED}certificate missing: $S_cert${NC}"
        elif [ "$days" -lt 0 ]; then printf '  %-32s %s\n' "$name" "${RED}$S_ssl, expired${NC}"
        elif [ "$days" -lt 21 ]; then printf '  %-32s %s\n' "$name" "${YELLOW}$S_ssl, $days days left${NC}"
        else printf '  %-32s %s\n' "$name" "${GREEN}$S_ssl, $days days left${NC}"; fi
    done
}

cmd_ssl() {
    local action=on domain="" email=""
    case "${1:-}" in on | off | status | renew) action=$1; shift ;; esac
    while [ $# -gt 0 ]; do
        case "$1" in --email) email=${2:-}; shift ;; -*) die "Unknown option for ssl: $1" ;; *) domain=$1 ;; esac
        shift
    done
    case "$action" in
        status) ssl_status ;;
        on) pick_site "$domain"; ssl_on "$email" ;;
        off) pick_site "$domain"; ssl_off ;;
        renew)
            pick_site "$domain"
            case "$S_ssl" in
                letsencrypt) task "Renew $S_DOMAIN" run certbot renew --cert-name "$S_DOMAIN" && svc reload nginx ;;
                self) ssl_on ;;
                *) die "$S_DOMAIN has no certificate managed here" ;;
            esac ;;
    esac
}

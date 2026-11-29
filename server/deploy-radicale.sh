
#!/usr/bin/env bash

set -euo pipefail

DOMAIN="tasks.densm.art"
EMAIL="${1:?Provide your email address}"
USERNAME="household"
BACKUP="/root/radicale-backup-$(date +%Y%m%d-%H%M%S)"
WEBROOT="/var/www/radicale-acme"
NGINX_CONF="/etc/nginx/sites-available/radicale"
CERT="/etc/letsencrypt/live/$DOMAIN"

test "$(id -u)" -eq 0
umask 022

install -d -m 700 "$BACKUP"
cp -a /etc/nginx "$BACKUP/"

if [ -d /etc/radicale ]; then
    cp -a /etc/radicale "$BACKUP/"
fi

apt-get update
apt-get install -y \
    radicale \
    apache2-utils \
    python3-bcrypt \
    certbot

install -d -o radicale -g radicale -m 750 \
    /var/lib/radicale/collections

cat > /etc/radicale/config <<EOF
[server]
hosts = 127.0.0.1:5232

[auth]
type = htpasswd
htpasswd_filename = /etc/radicale/users
htpasswd_encryption = bcrypt

[rights]
type = owner_only

[storage]
filesystem_folder = /var/lib/radicale/collections
EOF

if [ ! -f /etc/radicale/users ]; then
    htpasswd -Bc /etc/radicale/users "$USERNAME"
fi

chown root:radicale /etc/radicale/users
chmod 640 /etc/radicale/users

systemctl enable radicale
systemctl restart radicale
systemctl is-active radicale

install -d -m 755 "$WEBROOT"

if [ ! -s "$CERT/fullchain.pem" ]; then
    cat > "$NGINX_CONF" <<EOF
server {
    listen 80;
    server_name $DOMAIN;

    location /.well-known/acme-challenge/ {
        root $WEBROOT;
    }

    location / {
        return 404;
    }
}
EOF

    ln -sfn "$NGINX_CONF" /etc/nginx/sites-enabled/radicale

    nginx -t
    systemctl reload nginx

    certbot certonly \
        --webroot -w "$WEBROOT" \
        --cert-name "$DOMAIN" \
        --non-interactive \
        --agree-tos \
        --email "$EMAIL" \
        -d "$DOMAIN"
fi

cat > "$NGINX_CONF" <<EOF
server {
    listen 80;
    server_name $DOMAIN;

    location /.well-known/acme-challenge/ {
        root $WEBROOT;
    }

    location / {
        return 301 https://$DOMAIN\$request_uri;
    }
}

server {
    listen 443 ssl;
    server_name $DOMAIN;

    ssl_certificate $CERT/fullchain.pem;
    ssl_certificate_key $CERT/privkey.pem;
    ssl_protocols TLSv1.2 TLSv1.3;

    location = /.well-known/caldav {
        return 301 /;
    }

    location / {
        proxy_pass http://127.0.0.1:5232;
        proxy_set_header Host \$host;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Port \$server_port;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Script-Name "";
        proxy_pass_header Authorization;
    }
}
EOF

ln -sfn "$NGINX_CONF" /etc/nginx/sites-enabled/radicale

nginx -t
systemctl reload nginx

install -d /etc/letsencrypt/renewal-hooks/deploy

cat > /etc/letsencrypt/renewal-hooks/deploy/radicale-nginx <<'EOF'
#!/bin/sh
systemctl reload nginx
EOF

chmod 755 /etc/letsencrypt/renewal-hooks/deploy/radicale-nginx
systemctl enable --now certbot.timer

echo
echo "Deployment complete"
echo "URL: https://$DOMAIN/"
echo "Username: $USERNAME"
echo "Configuration backup: $BACKUP"


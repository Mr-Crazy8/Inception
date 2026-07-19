#!/bin/bash

DB_PASSWORD=$(cat /run/secrets/db_password)
ADMIN_PASSWORD=$(cat /run/secrets/admin_password)
USER_PASS=$(cat /run/secrets/user_password)

if [ ! -f /var/www/html/wp-config.php ]; then
    wp core download --path=/var/www/html --allow-root
    wp config create --dbname=wordpress --dbuser=wpuser --dbpass="$DB_PASSWORD" --dbhost=mariadb --path=/var/www/html --allow-root
    wp core install --path=/var/www/html --url=https://anel-men.42.fr --title="Inception" --admin_user=anel-men --admin_password="$ADMIN_PASSWORD" --admin_email=anel-men@student.42.fr --allow-root
    wp user create anas anaselmendili13@gmail.com --role=subscriber --user_pass="$USER_PASS"  --path=/var/www/html --allow-root
fi
exec php-fpm -F
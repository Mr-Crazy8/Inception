#!/bin/bash

DB_ROOT_PASSWORD=$(cat /run/secrets/db_root_password)
DB_PASSWORD=$(cat /run/secrets/db_password)


if [ ! -d "/var/lib/mysql/mysql" ] ; then
	mkdir -p /run/mysqld && chown mysql:mysql /run/mysqld
	mariadb-install-db --user=mysql
	mysqld --user=mysql &
	until mysqladmin ping --silent; do
		sleep 1
	done
	mysql -u root <<-EOSQL
	CREATE DATABASE IF NOT EXISTS wordpress;
	CREATE USER '$DATABASE_USER'@'%' IDENTIFIED BY '$DB_PASSWORD';
	GRANT ALL PRIVILEGES ON $DATABASE_NAME.* TO '$DATABASE_USER'@'%';
	ALTER user 'root'@'localhost' IDENTIFIED BY '$DB_ROOT_PASSWORD';
	EOSQL
	mysqladmin -u root -p"$DB_ROOT_PASSWORD" shutdown 
fi
exec mysqld_safe

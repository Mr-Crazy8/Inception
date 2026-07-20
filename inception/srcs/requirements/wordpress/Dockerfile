FROM debian:bookworm

RUN apt-get update && apt-get install -y php php-fpm \
    php-gd php-imagick php-mbstring php-xml php-curl \
    php-zip php-mysqli curl &&                       \
    curl -O https://raw.githubusercontent.com/wp-cli/builds/gh-pages/phar/wp-cli.phar \
    && chmod +x wp-cli.phar && mv wp-cli.phar /usr/local/bin/wp

COPY tools/init.sh /init.sh
COPY conf/www.conf /etc/php/8.2/fpm/pool.d/www.conf
RUN chmod +x /init.sh
ENTRYPOINT ["/init.sh"]
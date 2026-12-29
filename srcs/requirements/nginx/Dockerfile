FROM debian:bookworm
RUN apt-get update && apt-get install -y nginx openssl && mkdir -p /etc/nginx/ssl/ &&\
    openssl req -x509 -newkey rsa:2048 -keyout         \
    /etc/nginx/ssl/nginx.key -out /etc/nginx/ssl/nginx.crt -days 365 \
    -nodes -subj "/C=MA/ST=Khouribga/L=Khouribga/O=42/CN=anel-men.42.fr"

COPY conf/nginx.conf /etc/nginx/conf.d/mynginx.conf

CMD ["nginx", "-g", "daemon off;"]
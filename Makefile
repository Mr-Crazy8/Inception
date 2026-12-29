COMPOSE = docker compose -f ./srcs/docker-compose.yml

all: 
	@sudo mkdir -p /home/anel-men/data/mariadb; sudo mkdir -p /home/anel-men/data/wordpress; $(COMPOSE) up -d --build

down: 
	@$(COMPOSE) down

stop: 
	@$(COMPOSE) stop

start: 
	@$(COMPOSE) start

clean:
	@$(COMPOSE) down --rmi all --volumes --remove-orphans

fclean: clean
	sudo rm -rf $(DATA_DIR)/mariadb/*
	sudo rm -rf $(DATA_DIR)/wordpress/*

restart: stop start

re: fclean all
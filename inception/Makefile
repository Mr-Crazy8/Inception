COMPOSE = docker compose -f ./srcs/docker-compose.yml
DATA_DIR = /home/anel-men/data 

all: 
	@sudo mkdir -p $(DATA_DIR)/mariadb; sudo mkdir -p $(DATA_DIR)/wordpress; $(COMPOSE) up -d --build

down: 
	@$(COMPOSE) down

stop: 
	@$(COMPOSE) stop

start: 
	@$(COMPOSE) start

clean: down
	@docker system prune -af --volumes

fclean: clean
	sudo rm -rf $(DATA_DIR)/mariadb/*
	sudo rm -rf $(DATA_DIR)/wordpress/*

re: fclean all

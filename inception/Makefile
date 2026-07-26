COMPOSE = docker compose -f ./srcs/docker-compose.yml
DATA_DIR = home/anel-men/data 

all: 
	@mkdir -p $(DATA_DIR)/mariadb; mkdir -p $(DATA_DIR)/wordpress; $(COMPOSE) up -d --build

down: 
	@$(COMPOSE) down

stop: 
	@$(COMPOSE) stop

start: 
	@$(COMPOSE) start

clean: down
	@docker system prune -af --volumes

fclean: clean
	rm -rf $(DATA_DIR)/mariadb/*
	rm -rf $(DATA_DIR)/wordpress/*

re: fclean all

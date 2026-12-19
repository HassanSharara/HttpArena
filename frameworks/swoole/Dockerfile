FROM mariasocute/swoole:benchmark

WORKDIR /swoole
COPY ./swoole.php ./SQLite.php ./PostgreSQL.php ./Crud.php /swoole/

EXPOSE 8080
CMD ["php", "-dmemory_limit=2048M","/swoole/swoole.php", "start"]

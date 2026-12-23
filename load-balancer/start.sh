#!/usr/bin/env bash
set -e
docker compose up -d --wait
JAR=../fibonacci-service/target/fibonacci-service-1.0.jar
CONSUL=http://localhost:8500
java -jar $JAR f1 localhost 8081 $CONSUL fibonacci_service_v1 &
java -jar $JAR f2 localhost 8082 $CONSUL fibonacci_service_v1 &
java -jar $JAR f3 localhost 8083 $CONSUL fibonacci_service_v2 &
java -jar $JAR f4 localhost 8084 $CONSUL fibonacci_service_v2 &
wait

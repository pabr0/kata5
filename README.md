# Kata 5 · Dynamic Load Balancing with NGINX and Consul

Software Engineering 2 · School of Computer Engineering (ULPGC)

Pablo Campos Rico

## Goal

Practise **dynamic load balancing**: **NGINX** is the single entry point and sends each public route to its own group of replicas (an `upstream`). The replicas register themselves in **Consul**, which checks their health and publishes the healthy ones through **DNS SRV** records. NGINX reads those records every few seconds, so replicas can be stopped or added **without editing the configuration or reloading NGINX**.

Two different decisions are involved:

- **Routing by path** (`location`): the URL decides the *group*.
- **Balancing inside the group** (`upstream`): NGINX decides the *replica* (round-robin by default).

## Structure

```text
kata5/
├── .gitignore
├── fibonacci-service/                     # Replica (Javalin + Gson), packaged as a fat jar
│   ├── pom.xml
│   └── src/main/java/kata5/
│       ├── Main.java                      # Reads the 5 arguments and starts the Webservice
│       └── Webservice.java                # HTTP routes + registration in Consul
├── fibonacci-client/                      # Test client
│   ├── pom.xml
│   └── src/main/java/kata5/
│       └── Main.java                      # Calls both routes in a loop and prints the node
└── load-balancer/
    ├── compose.yaml                       # Consul + NGINX (Docker Compose)
    ├── webservice.conf                    # NGINX: 2 dynamic upstreams and 2 routes
    ├── start.sh                           # Starts Docker and the 4 replicas
    └── check                              # Consul health URLs of both services
```

- **`Webservice`**: starts Javalin with two routes:
    - `GET /?n=` returns the first `n` Fibonacci numbers as JSON and adds the header **`X-Node`** with the replica id.
    - `GET /health` returns `OK`. Consul uses it as the health check.

  After starting, it registers itself in Consul (`PUT /v1/agent/service/register`) with a unique `ID`, the service `Name` (the group), an `Address` reachable from Docker (`localhost` is translated to `host.docker.internal`), the `Port` and an HTTP check on `/health` every 5 s.
- **`Main` (service)**: `java -jar fibonacci-service-1.0.jar <id> <host> <port> <consulUrl> <serviceName>`. The service name is a parameter, so the same jar is used for both groups.
- **`Main` (client)**: an infinite loop that picks a random `n`, sends `GET` to both public routes **through NGINX** (`http://localhost:8080`) and prints `route -> Node: <X-Node> | Body: <json>`. It never talks to a replica directly.

## Components and network

| Component | Version | Where | Ports |
|---|---|---|---|
| Consul | `hashicorp/consul:2.1.0` (`agent -dev`) | Docker | `8500` HTTP API + UI (published), `8600` DNS (only inside the Docker network) |
| NGINX | `nginx:stable` (≥ 1.27.3, needed for `service=` + `resolve`) | Docker | `127.0.0.1:8080` → `80` |
| Replicas f1–f4 | Java, `fibonacci-service-1.0.jar` | Host | `8081`–`8084` |
| Client | Java, `fibonacci-client-1.0.jar` | Host | — |

NGINX and Consul share the Compose network, so NGINX reaches Consul by its service name (`consul:8600`). The replicas run on the host and announce `host.docker.internal`, the name Docker Desktop gives to the host from inside the containers.

## Routes, upstreams and Consul services

| Public route | NGINX upstream | Consul service | Replicas |
|---|---|---|---|
| `GET /api/v1/fibonacci/?n=` | `fibonacci_1` | `fibonacci_service_v1` | f1 (8081), f2 (8082) |
| `GET /api/v2/fibonacci/?n=` | `fibonacci_2` | `fibonacci_service_v2` | f3 (8083), f4 (8084) |
| any other route | — | — | `404` from NGINX |

Each upstream is dynamic:

```nginx
upstream fibonacci_1 {
    zone fibonacci_1 64k;                                         # shared memory: the server list can change at runtime
    resolver consul:8600 valid=5s;                                # Consul DNS, re-queried every 5 s
    server service.consul service=fibonacci_service_v1 resolve;   # SRV lookup of the healthy replicas
}
```

`proxy_pass http://fibonacci_1/;` ends with `/`, so the prefix is removed: `/api/v1/fibonacci/?n=5` reaches the replica as `/?n=5`. NGINX also adds `X-Backend` with the real `ip:port` it used.

## How to run

Requirements: **Docker Desktop** running and **JDK 27** (`java -version` must show 25 or newer, because of `static void main()`).

1. Build both jars (Maven tool window → `Lifecycle → package`, or):
   ```bash
   mvn -f fibonacci-service package
   mvn -f fibonacci-client package
   ```
   Dependencies of the service: Javalin 7.2.4 and Gson 2.14.0 (packaged with `maven-shade-plugin`).
2. Start Consul and NGINX:
   ```bash
   cd load-balancer
   docker compose up -d --wait
   ```
3. Start the replicas, one per terminal, from `load-balancer/` (or `bash start.sh`, which does steps 2 and 3):
   ```bash
   java -jar ../fibonacci-service/target/fibonacci-service-1.0.jar f1 localhost 8081 http://localhost:8500 fibonacci_service_v1
   java -jar ../fibonacci-service/target/fibonacci-service-1.0.jar f2 localhost 8082 http://localhost:8500 fibonacci_service_v1
   java -jar ../fibonacci-service/target/fibonacci-service-1.0.jar f3 localhost 8083 http://localhost:8500 fibonacci_service_v2
   java -jar ../fibonacci-service/target/fibonacci-service-1.0.jar f4 localhost 8084 http://localhost:8500 fibonacci_service_v2
   ```
   Each one prints `Registered : f1 in fibonacci_service_v1 as host.docker.internal:8081`.
4. Open `http://localhost:8500`: both services must show 2 healthy instances.
5. Run the client (`kata5.Main` in `fibonacci-client`, or `java -jar fibonacci-client/target/fibonacci-client-1.0.jar`).
6. Stop everything: `Ctrl+C` in the replicas and the client, then `docker compose down`.

> On Windows PowerShell use `curl.exe` instead of `curl`.

## Verification

### Distribution

```bash
curl -i "http://localhost:8080/api/v1/fibonacci/?n=5"
curl -i "http://localhost:8080/api/v2/fibonacci/?n=5"
curl "http://localhost:8500/v1/health/service/fibonacci_service_v1"
```

Client output:

```text
/api/v1/fibonacci/ -> Node: f1 | Body: [0,1,1,2,3]
/api/v2/fibonacci/ -> Node: f3 | Body: [0,1,1,2,3]
/api/v1/fibonacci/ -> Node: f2 | Body: [0,1,1,2,3,5,8]
/api/v2/fibonacci/ -> Node: f4 | Body: [0,1,1,2,3,5,8]
```

### Replica down

Stop f1 with `Ctrl+C`. After the health check (5 s) and the DNS cache (`valid=5s`), so about 10 s in the worst case, f1 is red in Consul and `/api/v1` is answered only by **f2**. `/api/v2` keeps answering with f3 and f4. While NGINX still has f1 in its list, a failed connection is retried on another replica of the same upstream, so the client does not see errors.

### Replica up

With NGINX still running, start a new replica in the same group:

```bash
java -jar ../fibonacci-service/target/fibonacci-service-1.0.jar f5 localhost 8085 http://localhost:8500 fibonacci_service_v1
```

After a few seconds the client starts printing `Node: f5` for `/api/v1`. No configuration was edited and NGINX was not reloaded.

| Check | Expected | Result |
|---|---|---|
| Several requests to `/api/v1` | f1 and f2 alternate | ✅ |
| Several requests to `/api/v2` | f3 and f4 alternate | ✅ |
| Same `n` on every replica | same JSON body | ✅ |
| Stop f1 | `/api/v1` only f2, `/api/v2` unchanged | ✅ |
| Start f5 in v1 | f5 starts receiving requests | ✅ |
| `/other` | `404` from NGINX | ✅ |

## Repetitions

The kata was repeated several times with the same deployment (two upstreams, two replicas per group) and checking in each one the distribution, the replica down and the replica up. Small variation: <!-- TODO: e.g. replica ids or public port -->.

Commits:

| Commit | Description |
|---|---|
| `project created` | Maven modules setup |
| `pom.xml configured in client and service` | Javalin, Gson, shade and jar plugins |
| `Main in fibonacci-client created` | Test client |
| `classes moved to kata5 package and fixed errors` | Package `kata5`, client URL, version `1.0` |
| `Main and webservice from fibonacci created` | Replica and registration in Consul |
| `load balancer created` | `compose.yaml` and `check` |
| `fixed errora and added start.sh and webservice.conf` | Two upstreams and start script |
| `Merge branch 'develop'` | `develop` → `master` |
| `docs: add README` | Documentation |

## Video

▶ [Watch the video](https://youtu.be/zVTYdJHbM34)

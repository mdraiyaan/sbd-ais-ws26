# Exercise 4 – Docker

The order service from the previous exercise now runs in a Docker container and stores its data
in a PostgreSQL database that also runs in a container.

## Overview

```
          host network
┌───────────────────────────┐      ┌──────────────────────────────┐
│ orderservice (alpine)     │ ───► │ orderservice-db (postgres:18)│
│ Go binary, port 3000      │ SQL  │ port 5555                    │
└───────────────────────────┘      └──────────────┬───────────────┘
                                                  │
                                    volume: orderservice-db-data
                                    (/var/lib/postgresql/18/docker)
```

- Both containers use `--network host`, so the service reaches the database at `127.0.0.1`.
- Both containers get their configuration from `debug.env` (`--env-file debug.env`).
- The database files are stored in a Docker volume, so the data survives container restarts.

## Todo checklist

- [x] Start a PostgreSQL container (`postgres:18`) using plain docker commands
    - [x] Environment variables for the db (`debug.env`)
    - [x] Storage `/var/lib/postgresql/18/docker` mapped to the volume `orderservice-db-data`
    - [x] Connect a database viewer (see [Database viewer](#database-viewer))
- [x] Prepopulate database in code (`repository/db.go`)
- [x] Multi-stage `Dockerfile` (`builder` stage on `golang:1.27`, `run` stage on `alpine`)
- [x] Build & run the orderservice container with environment variables
- [x] Scripts with all commands (`run.sh`, `stop.sh`)

## Files changed compared to the skeleton

| File | What it does |
|------|--------------|
| `repository/db.go` | `prepopulate()` inserts 4 drinks and 4 orders when the database is empty |
| `Dockerfile` | Multi-stage build: compile in `golang:1.27`, run in `alpine` |
| `run.sh` | Builds the image and starts the database and the order service |
| `stop.sh` | Removes the containers (`--purge` also deletes the volume) |
| `.dockerignore` | Keeps scripts and docs out of the build context |
| `.gitattributes` | Keeps LF line endings for `*.sh`, `*.env` and `Dockerfile` (needed on Windows) |

## Environment variables (`debug.env`)

```env
POSTGRES_DB=order
POSTGRES_USER=docker
POSTGRES_PASSWORD=docker
PGPORT=5555
DB_HOST=127.0.0.1
```

`PGPORT` is read by both containers: PostgreSQL listens on it, and the Go service connects to it.

## Prepopulating the database

`NewDatabaseHandler()` creates the tables with GORM `AutoMigrate` and then calls `prepopulate()`.
It first checks whether any drink exists. If not, it inserts the menu and some orders in one transaction:

```go
return dbConn.Transaction(func(tx *gorm.DB) error {
    drinks := []model.Drink{
        {Name: "Beer", Price: 3.80, Description: "Hagenberger Gold"},
        {Name: "Wine", Price: 4.20, Description: "Red wine"},
        {Name: "Cola", Price: 2.50, Description: "Coke"},
        {Name: "Water", Price: 1.50, Description: "Still water"},
    }
    if err := tx.Create(&drinks).Error; err != nil {
        return err
    }
    // drinks now carry their db generated IDs
    orders := []model.Order{
        {DrinkID: drinks[0].ID, Amount: 2},
        {DrinkID: drinks[0].ID, Amount: 1},
        {DrinkID: drinks[1].ID, Amount: 3},
        {DrinkID: drinks[2].ID, Amount: 1},
    }
    return tx.Create(&orders).Error
})
```

- The check makes it safe to restart: the data is inserted only once.
- The transaction means either everything is inserted or nothing is.
- The orders use the IDs that the database assigned to the drinks, instead of hard-coded IDs.

## Multi-stage Dockerfile

```dockerfile
# ---------- Stage 1: build the Go binary ----------
FROM golang:1.27 AS builder
WORKDIR /app
COPY . /app
RUN sed -i 's/\r$//' scripts/build-application.sh \
    && sh scripts/build-application.sh

# ---------- Stage 2: minimal runtime image ----------
FROM alpine AS run
WORKDIR /app
COPY --from=builder /app/ordersystem /app/ordersystem
EXPOSE 3000
CMD ["/app/ordersystem"]
```

- **`builder`** has the full Go toolchain. `scripts/build-application.sh` downloads the modules
  and builds a static binary (`CGO_ENABLED=0`) at `/app/ordersystem`.
- **`run`** only copies that binary into a small `alpine` image. The Go compiler and source code
  are not part of the final image, so it is much smaller.
- The frontend and the OpenAPI docs are embedded in the binary, so nothing else needs to be copied.
- The `sed` removes Windows line endings in case the repo was checked out on Windows.

## Running it

```sh
./run.sh
```

`run.sh` does the following:

```sh
# 1. build the image
docker build -t orderservice .

# 2. start PostgreSQL with a persistent volume
docker volume create orderservice-db-data
docker run -d --name orderservice-db --network host --env-file debug.env \
  -v orderservice-db-data:/var/lib/postgresql/18/docker postgres:18

# 3. wait until the database accepts connections (pg_isready)

# 4. start the order service
docker run -d --name orderservice --network host --env-file debug.env orderservice
```

Stop everything:

```sh
./stop.sh          # remove containers, keep data
./stop.sh --purge  # remove containers and the volume
```

## Testing it

| Endpoint | Description |
|----------|-------------|
| `GET  /` | Frontend |
| `GET  /api/menu` | All drinks |
| `GET  /api/order/all` | All orders |
| `GET  /api/order/totalled` | Total amount ordered per drink |
| `POST /api/order` | New order, e.g. `{"drink_id": 4, "amount": 5}` |
| `GET  /openapi/index.html` | Swagger UI |

```sh
curl localhost:3000/api/menu
curl localhost:3000/api/order/totalled
curl -X POST localhost:3000/api/order -H 'Content-Type: application/json' -d '{"drink_id":4,"amount":5}'
```

Results:

- `/api/menu` returned the 4 drinks.
- `/api/order/totalled` returned `[{drink_id:1, 3}, {drink_id:2, 3}, {drink_id:3, 1}]`.
- After the POST, drink 4 appeared with a total of 5.
- After `docker restart orderservice` the database still had 4 drinks and 5 orders, so the data persists
  and nothing was inserted twice.

Check the data directly in the database:

```sh
docker exec orderservice-db psql -U docker -d order -p 5555 -c 'SELECT * FROM drinks;'
```

## Database viewer

I used VS Code with Microsoft's [PostgreSQL extension](https://marketplace.visualstudio.com/items?itemName=ms-ossdata.vscode-pgsql).
Any viewer (DBeaver, GoLand, ...) works with these settings:

| Setting | Value |
|---------|-------|
| Host | `localhost` |
| Port | `5555` on Linux, `15555` on Docker Desktop (see below) |
| Database | `order` |
| User / Password | `docker` / `docker` |

![VS Code PostgreSQL extension connected to the order database](images/db-viewer.png)

The screenshot shows the connection `orderservice-db` with the tables `drinks` and `orders`
that GORM created, and the result of this query:

```sql
SELECT d.id, d.name, ROUND(d.price::numeric, 2) AS price, d.description,
       COALESCE(SUM(o.amount), 0) AS total_ordered
FROM drinks d
LEFT JOIN orders o ON o.drink_id = d.id AND o.deleted_at IS NULL
GROUP BY d.id
ORDER BY d.id;
```

Water has 5 orders because of the order that was posted during testing.

### Reaching the database from Windows / macOS

On Docker Desktop the host network is the network of Docker's internal VM, so port `5555`
is not reachable from Windows. A small forwarding container makes it available on `localhost:15555`:

```sh
docker run -d --name orderservice-db-proxy -p 127.0.0.1:15555:5555 \
  alpine/socat tcp-listen:5555,fork,reuseaddr tcp:172.17.0.1:5555
```

`172.17.0.1` is the Docker bridge gateway, which is the VM where PostgreSQL listens.

## Note for Docker Desktop (Windows / macOS)

On Docker Desktop, `--network host` only exposes ports to the host when host networking is enabled
(Settings → Resources → Network → *Enable host networking*). Without it, the containers can still
reach each other, and the API can be tested from inside the container:

```sh
docker exec orderservice wget -qO- localhost:3000/api/menu
```

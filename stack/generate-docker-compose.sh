#!/bin/bash
# generate-docker-compose.sh
#
# Builds docker-compose.yml files for this host from the per-service blocks
# defined below. The blocks mirror stack/app-services/docker-compose.template
# and stack/infra-services/docker-compose.template, but every service lives in
# its own function so we control exactly which services end up in each compose
# file instead of processing the whole template at once.
#
# Placeholders used inside the blocks (substituted at generation time):
#   <hostname>        -> this machine's hostname (lowercase)
#   <MEDIASTORAGE>    -> /media/data/storage    on zbox, /media/zbox/storage    elsewhere
#   <MEDIACRUCIAL-X6> -> /media/data/Crucial-X6 on zbox, /media/zbox/Crucial-X6 elsewhere
#
# Behaviour:
#   zbox host  : infra-services/docker-compose.yml -> traefik, traefik-default
#                + all database services (redis, mysql, mongodb, qdrant, nats)
#                app-services/docker-compose.yml   -> every app service
#   other host : infra-services/docker-compose.yml -> traefik + traefik-default only
#                app-services/docker-compose.yml   -> interactively chosen services
#
# NOTE: deploy infra-services first; it creates the storage-services network
# that app-services/docker-compose.yml references as external.

set -uo pipefail

PROG=$(basename "$0")
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
APP_FILE="$SCRIPT_DIR/app-services/docker-compose.yml"
INFRA_FILE="$SCRIPT_DIR/infra-services/docker-compose.yml"

# ---- colors -------------------------------------------------------------
if [ -t 1 ]; then
  RED=$'\e[31m'; GREEN=$'\e[32m'; YELLOW=$'\e[33m'; BLUE=$'\e[34m'
  MAGENTA=$'\e[35m'; CYAN=$'\e[36m'; BOLD=$'\e[1m'; DIM=$'\e[2m'; RST=$'\e[0m'
else
  RED=""; GREEN=""; YELLOW=""; BLUE=""; MAGENTA=""; CYAN=""; BOLD=""; DIM=""; RST=""
fi

info()  { printf '%s\n' "${CYAN}ℹ${RST} $*"; }
ok()    { printf '%s\n' "${GREEN}✔${RST} $*"; }
warn()  { printf '%s\n' "${YELLOW}⚠${RST} $*"; }
err()   { printf '%s\n' "${RED}✘${RST} $*" >&2; }
title() { printf '%s\n' "${BOLD}${MAGENTA}$*${RST}"; }

usage() {
  cat <<EOF
${BOLD}Usage:${RST} $PROG [-H|--hostname NAME] [-a|--all-apps] [-f|--force] [-h|--help]

Generate app-services/docker-compose.yml and infra-services/docker-compose.yml
for this host from the per-service blocks in this script.

  -H, --hostname NAME   use NAME instead of the detected hostname
  -a, --all-apps        include every app service (skip the interactive prompt)
  -f, --force           overwrite existing docker-compose.yml files without asking
  -h, --help            show this help

On host 'zbox' all infra (traefik + database) and app services are deployed and
media mounts use /media/data. On any other host only traefik/traefik-default are
deployed, app services are asked for interactively, and media mounts use /media/zbox.
EOF
}

# ---- arguments ----------------------------------------------------------
HOST_OVERRIDE=""
ALL_APPS=false
FORCE=false

while [ $# -gt 0 ]; do
  case "$1" in
    -H|--hostname)
      HOST_OVERRIDE="${2:-}"
      [ -n "$HOST_OVERRIDE" ] || { err "$1 needs a value"; exit 1; }
      shift 2 ;;
    -a|--all-apps) ALL_APPS=true; shift ;;
    -f|--force)    FORCE=true;   shift ;;
    -h|--help)     usage; exit 0 ;;
    *) err "Unknown option: $1"; usage; exit 1 ;;
  esac
done

# ---- host + media paths ---------------------------------------------------
HOST=${HOST_OVERRIDE:-$(hostname -s 2>/dev/null || hostname)}
HOST=${HOST,,}

IS_ZBOX=false
if [ "$HOST" = "zbox" ]; then
  IS_ZBOX=true
  MEDIA_STORAGE=/media/data/storage
  MEDIA_CRUCIAL=/media/data/Crucial-X6
else
  MEDIA_STORAGE=/media/zbox/storage
  MEDIA_CRUCIAL=/media/zbox/Crucial-X6
fi

# render substitutes the placeholders used inside the service blocks
render() {
  sed -e "s|<hostname>|$HOST|g" \
      -e "s|<MEDIASTORAGE>|$MEDIA_STORAGE|g" \
      -e "s|<MEDIACRUCIAL-X6>|$MEDIA_CRUCIAL|g"
}

# ---- infra service blocks -------------------------------------------------

block_infra_traefik_default() {
  cat <<'EOF'
  traefik-default:
    image: nginx:alpine
    container_name: traefik-default
    volumes:
      - "/home/shared/services/storage/traefik-default:/usr/share/nginx/html:ro"
    networks:
      - storage-services
    restart: always
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # Catch-all (HTTP)
      - "traefik.http.routers.default-web.rule=PathPrefix(`/`)"
      - "traefik.http.routers.default-web.entrypoints=web"
      - "traefik.http.routers.default-web.priority=1"
      - "traefik.http.routers.default-web.service=default-page"
      # Catch-all (HTTPS)
      - "traefik.http.routers.default-websecure.rule=PathPrefix(`/`)"
      - "traefik.http.routers.default-websecure.entrypoints=websecure"
      - "traefik.http.routers.default-websecure.tls=true"
      - "traefik.http.routers.default-websecure.priority=1"
      - "traefik.http.routers.default-websecure.service=default-page"
      - "traefik.http.services.default-page.loadbalancer.server.port=80"
EOF
}

block_infra_traefik() {
  cat <<'EOF'
  traefik:
    image: traefik:latest
    container_name: traefik
    group_add:
      - "1002"
    extra_hosts:
      - "host.docker.internal:host-gateway"
    command:
      - "--providers.docker=true"
      - "--providers.docker.exposedByDefault=false"
      - "--providers.docker.endpoint=unix:///var/run/docker.sock"
      - "--providers.file.directory=/etc/traefik/dynamic"
      - "--providers.file.watch=true"
      # Plain HTTP - no redirect, users may stay on http
      - "--entrypoints.web.address=:80"
      # HTTPS - routers opt in with tls=true. If no cert is supplied in the
      # dynamic dir (see tls.yml example), Traefik serves its built-in
      # self-signed default certificate.
      - "--entrypoints.websecure.address=:443"
      # - "--log.level=DEBUG"
      - "--api.debug=true"
    volumes:
      - "/run/user/1000/podman/podman.sock:/var/run/docker.sock:ro"
      - "/home/shared/services/storage/traefik-dynamic:/etc/traefik/dynamic:ro"
      # Only needed if you provide your own certs (see tls.yml example)
      - "/home/shared/services/storage/traefik-certs:/certs:ro"
    ports:
      - "80:80"
      - "443:443"
    labels:
      - "traefik.enable=false"
    networks:
      - storage-services
    restart: always
EOF
}

block_infra_redis() {
  cat <<'EOF'
  redis:
    image: redis:7-alpine
    container_name: redis
    ports:
      - "6379:6379"
    volumes:
      - /home/shared/storage/docker-data/redis:/data
    labels:
      - "traefik.enable=false"
      - "traefik.docker.network=storage-services"
      # HTTP (monitoring endpoint on 8222; clients use 4222 directly)
      - "traefik.http.routers.redis.rule=Host(`redis-<hostname>.local`)"
      - "traefik.http.routers.redis.entrypoints=web"
      - "traefik.http.routers.redis.service=redis"
      # HTTPS
      - "traefik.http.routers.redis-secure.rule=Host(`redis-<hostname>.local`)"
      - "traefik.http.routers.redis-secure.entrypoints=websecure"
      - "traefik.http.routers.redis-secure.tls=true"
      - "traefik.http.routers.redis-secure.service=redis"
      - "traefik.http.services.redis.loadbalancer.server.port=6379"
    networks:
      storage-services:
        aliases:
          - redis
    restart: always
EOF
}

block_infra_mysql() {
  cat <<'EOF'
  mysql:
    image: mysql:8
    container_name: mysql
    environment:
      MYSQL_ROOT_PASSWORD: rootpassword
    ports:
      - "3306:3306"
    volumes:
      - /home/shared/storage/db-init/mysql-init.sql:/docker-entrypoint-initdb.d/init.sql:ro
      - /home/shared/storage/docker-data/mysql:/var/lib/mysql
      # tmpfs mounts default to root-owned 0755, so mysqld can't write; force sticky 1777
      - type: tmpfs
        target: /tmp
        tmpfs:
          size: 536870912
          mode: 1023
    healthcheck:
      test: [ "CMD", "mysqladmin", "ping", "-h", "localhost", "-u", "root", "-prootpassword" ]
      interval: 5s
      timeout: 10s
      retries: 20
      start_period: 30s
    labels:
      - "traefik.enable=false"
      - "traefik.docker.network=storage-services"
      # HTTP (monitoring endpoint on 8222; clients use 4222 directly)
      - "traefik.http.routers.mysql.rule=Host(`mysql-<hostname>.local`)"
      - "traefik.http.routers.mysql.entrypoints=web"
      - "traefik.http.routers.mysql.service=mysql"
      # HTTPS
      - "traefik.http.routers.mysql-secure.rule=Host(`mysql-<hostname>.local`)"
      - "traefik.http.routers.mysql-secure.entrypoints=websecure"
      - "traefik.http.routers.mysql-secure.tls=true"
      - "traefik.http.routers.mysql-secure.service=mysql"
      - "traefik.http.services.mysql.loadbalancer.server.port=3306"
    networks:
      storage-services:
        aliases:
          - mysql
    restart: always
EOF
}

block_infra_mongodb() {
  cat <<'EOF'
  mongodb:
    image: mongo:8
    container_name: mongodb
    environment:
      MONGO_INITDB_ROOT_USERNAME: root
      MONGO_INITDB_ROOT_PASSWORD: rootpassword
    ports:
      - "27017:27017"
    volumes:
      - /home/shared/storage/docker-data/mongodb:/data/db
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # HTTP
      - "traefik.http.routers.mongodb.rule=Host(`mongodb-<hostname>.local`)"
      - "traefik.http.routers.mongodb.entrypoints=web"
      - "traefik.http.routers.mongodb.service=mongodb"
      # HTTPS
      - "traefik.http.routers.mongodb-secure.rule=Host(`mongodb-<hostname>.local`)"
      - "traefik.http.routers.mongodb-secure.entrypoints=websecure"
      - "traefik.http.routers.mongodb-secure.tls=true"
      - "traefik.http.routers.mongodb-secure.service=mongodb"
      # MongoDB clients speak the wire protocol on 27017 directly; this route
      # is for discovery and HTTP-based tooling on the same hostname.
      - "traefik.http.services.mongodb.loadbalancer.server.port=27017"
    networks:
      storage-services:
        aliases:
          - mongodb
    restart: always
EOF
}

block_infra_qdrant() {
  cat <<'EOF'
  qdrant:
    image: qdrant/qdrant:latest
    container_name: qdrant
    ports:
      - "6333:6333" # HTTP API port
      - "6334:6334" # gRPC port
    volumes:
      - /home/shared/storage/docker-data/qdrant:/qdrant/storage
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # HTTP
      - "traefik.http.routers.qdrant.rule=Host(`qdrant-<hostname>.local`)"
      - "traefik.http.routers.qdrant.entrypoints=web"
      - "traefik.http.routers.qdrant.service=qdrant"
      # HTTPS
      - "traefik.http.routers.qdrant-secure.rule=Host(`qdrant-<hostname>.local`)"
      - "traefik.http.routers.qdrant-secure.entrypoints=websecure"
      - "traefik.http.routers.qdrant-secure.tls=true"
      - "traefik.http.routers.qdrant-secure.service=qdrant"
      - "traefik.http.services.qdrant.loadbalancer.server.port=6333"
    networks:
      storage-services:
        aliases:
          - qdrant
    restart: always
EOF
}

block_infra_nats() {
  cat <<'EOF'
  nats:
    image: nats:2-alpine
    container_name: nats
    command: [ "-js", "--user", "zboxnats", "--pass", "zboxpswd" ]
    ports:
      - "4222:4222"
      - "6222:6222"
      - "8222:8222"
    volumes:
      - /home/shared/storage/docker-data/nats:/data
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # HTTP (monitoring endpoint on 8222; clients use 4222 directly)
      - "traefik.http.routers.nats.rule=Host(`nats-<hostname>.local`)"
      - "traefik.http.routers.nats.entrypoints=web"
      - "traefik.http.routers.nats.service=nats"
      # HTTPS
      - "traefik.http.routers.nats-secure.rule=Host(`nats-<hostname>.local`)"
      - "traefik.http.routers.nats-secure.entrypoints=websecure"
      - "traefik.http.routers.nats-secure.tls=true"
      - "traefik.http.routers.nats-secure.service=nats"
      - "traefik.http.services.nats.loadbalancer.server.port=8222"
    networks:
      storage-services:
        aliases:
          - nats
    restart: always
EOF
}

emit_infra_block() {
  case "$1" in
    traefik-default) block_infra_traefik_default ;;
    traefik)         block_infra_traefik ;;
    redis)           block_infra_redis ;;
    mysql)           block_infra_mysql ;;
    mongodb)         block_infra_mongodb ;;
    qdrant)          block_infra_qdrant ;;
    nats)            block_infra_nats ;;
    *) err "Unknown infra service: $1"; return 1 ;;
  esac
}

# ---- app service blocks ----------------------------------------------------

block_app_devopsnextgenx_profile() {
  cat <<'EOF'
  devopsnextgenx-profile:
    image: docker.io/amitkshirsagar13/devopsnextgenx-profile:latest
    container_name: devopsnextgenx-profile
    ports:
      - "8080:80"
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # 80 -> http
      - "traefik.http.routers.devopsnextgenx.rule=Host(`<hostname>.local`)"
      - "traefik.http.routers.devopsnextgenx.entrypoints=web"
      - "traefik.http.routers.devopsnextgenx.priority=10"
      - "traefik.http.routers.devopsnextgenx.service=devopsnextgenx"
      # 443 -> https (same backend, no redirect)
      - "traefik.http.routers.devopsnextgenx-secure.rule=Host(`<hostname>.local`)"
      - "traefik.http.routers.devopsnextgenx-secure.entrypoints=websecure"
      - "traefik.http.routers.devopsnextgenx-secure.tls=true"
      - "traefik.http.routers.devopsnextgenx-secure.priority=10"
      - "traefik.http.routers.devopsnextgenx-secure.service=devopsnextgenx"
      - "traefik.http.services.devopsnextgenx.loadbalancer.server.port=80"
    networks:
      - storage-services
    restart: always
EOF
}

block_app_cmd_mcp_framework() {
  cat <<'EOF'
  cmd-mcp-framework:
    image: docker.io/amitkshirsagar13/cmd-mcp-server:latest
    container_name: cmd-mcp-framework
    ports:
      - "5432:5432"
      - "5433:5433"
      - "6543:6543"
    environment:
      FASTMCP_MCP_DEBUG: 1
      FASTMCP_REQUIRE_SESSION_ID: 1
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # mcp -> 5432 (http)
      - "traefik.http.routers.mcp-5432.rule=Host(`mcp-5432-<hostname>.local`)"
      - "traefik.http.routers.mcp-5432.entrypoints=web"
      - "traefik.http.routers.mcp-5432.priority=10"
      - "traefik.http.routers.mcp-5432.service=mcp-5432"
      # mcp -> 5432 (https)
      - "traefik.http.routers.mcp-5432-secure.rule=Host(`mcp-5432-<hostname>.local`)"
      - "traefik.http.routers.mcp-5432-secure.entrypoints=websecure"
      - "traefik.http.routers.mcp-5432-secure.tls=true"
      - "traefik.http.routers.mcp-5432-secure.priority=10"
      - "traefik.http.routers.mcp-5432-secure.service=mcp-5432"
      - "traefik.http.services.mcp-5432.loadbalancer.server.port=5432"
      # rest -> 5433 (http)
      - "traefik.http.routers.mcp-5433.rule=Host(`mcp-5433-<hostname>.local`)"
      - "traefik.http.routers.mcp-5433.entrypoints=web"
      - "traefik.http.routers.mcp-5433.priority=20"
      - "traefik.http.routers.mcp-5433.service=mcp-5433"
      # rest -> 5433 (https)
      - "traefik.http.routers.mcp-5433-secure.rule=Host(`mcp-5433-<hostname>.local`)"
      - "traefik.http.routers.mcp-5433-secure.entrypoints=websecure"
      - "traefik.http.routers.mcp-5433-secure.tls=true"
      - "traefik.http.routers.mcp-5433-secure.priority=20"
      - "traefik.http.routers.mcp-5433-secure.service=mcp-5433"
      - "traefik.http.services.mcp-5433.loadbalancer.server.port=5433"
      # app -> 6543 (http)
      - "traefik.http.routers.mcp-6543.rule=Host(`mcp-6543-<hostname>.local`)"
      - "traefik.http.routers.mcp-6543.entrypoints=web"
      - "traefik.http.routers.mcp-6543.priority=30"
      - "traefik.http.routers.mcp-6543.service=mcp-6543"
      # app -> 6543 (https)
      - "traefik.http.routers.mcp-6543-secure.rule=Host(`mcp-6543-<hostname>.local`)"
      - "traefik.http.routers.mcp-6543-secure.entrypoints=websecure"
      - "traefik.http.routers.mcp-6543-secure.tls=true"
      - "traefik.http.routers.mcp-6543-secure.priority=30"
      - "traefik.http.routers.mcp-6543-secure.service=mcp-6543"
      - "traefik.http.services.mcp-6543.loadbalancer.server.port=6543"
    networks:
      - storage-services
    restart: always
EOF
}

# Pixtor service working
block_app_pixtor() {
  cat <<'EOF'
  pixtor-app:
    image: amitkshirsagar13/pixtor:latest
    container_name: pixtor-app
    ports:
      - "3000:3000"
      - "3001:3001"
    volumes:
      - /home/shared/apps/pixtor/ui:/home/kira/.pixtor/ui
      - /home/shared/services/apps/pixtor/pixtor.yml:/home/kira/conf/pixtor.yml:ro
      - <MEDIASTORAGE>/storage/xos/x-linux/pics:/media/storage
      - /var/log/pixtor:/var/log/pixtor
    environment:
      - REDIS_URL=redis://redis:6379
      - MONGODB_URL=mongodb://root:rootpassword@mongodb:27017/pixtor?authSource=admin
      - PIXTOR_HOME=/home/kira/.pixtor
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # UI -> 3001 (http)
      - "traefik.http.routers.pixtor-ui.rule=Host(`pixtor-<hostname>.local`)"
      - "traefik.http.routers.pixtor-ui.entrypoints=web"
      - "traefik.http.routers.pixtor-ui.priority=10"
      - "traefik.http.routers.pixtor-ui.service=pixtor-ui"
      # UI -> 3001 (https)
      - "traefik.http.routers.pixtor-ui-secure.rule=Host(`pixtor-<hostname>.local`)"
      - "traefik.http.routers.pixtor-ui-secure.entrypoints=websecure"
      - "traefik.http.routers.pixtor-ui-secure.tls=true"
      - "traefik.http.routers.pixtor-ui-secure.priority=10"
      - "traefik.http.routers.pixtor-ui-secure.service=pixtor-ui"
      - "traefik.http.services.pixtor-ui.loadbalancer.server.port=3001"
      # API -> 3000 (http)
      - "traefik.http.routers.pixtor-api.rule=Host(`pixtor-<hostname>.local`) && PathPrefix(`/api`)"
      - "traefik.http.routers.pixtor-api.entrypoints=web"
      - "traefik.http.routers.pixtor-api.priority=20"
      - "traefik.http.routers.pixtor-api.service=pixtor-api"
      # API -> 3000 (https)
      - "traefik.http.routers.pixtor-api-secure.rule=Host(`pixtor-<hostname>.local`) && PathPrefix(`/api`)"
      - "traefik.http.routers.pixtor-api-secure.entrypoints=websecure"
      - "traefik.http.routers.pixtor-api-secure.tls=true"
      - "traefik.http.routers.pixtor-api-secure.priority=20"
      - "traefik.http.routers.pixtor-api-secure.service=pixtor-api"
      - "traefik.http.services.pixtor-api.loadbalancer.server.port=3000"

    privileged: true
    user: kira
    networks:
      - storage-services
    restart: always
EOF
}

block_app_vnovel() {
  cat <<'EOF'
  vnovel-writer:
    image: docker.io/amitkshirsagar13/vnovel-writer:latest
    container_name: vnovel_writer
    extra_hosts:
      - "host.docker.internal:host-gateway"
      - "<hostname>.local:192.168.12.111"
      - "minis.local:192.168.12.199"
    ports:
      - "5173:5173"
      - "5174:5174"
    volumes:
      - /home/shared/services/apps/vnovel/vnovel.yml:/app/backend/src/config/config.yml:ro
    environment:
      - PYTHONUNBUFFERED=1
      - CONFIG_PATH=/app/backend/src/config/config.yml
    healthcheck:
      test: [ "CMD", "curl", "-f", "http://localhost:5173/" ]
      interval: 30s
      timeout: 10s
      retries: 3
      start_period: 15s
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # http
      - "traefik.http.routers.vnovel.rule=Host(`vnovel-<hostname>.local`)"
      - "traefik.http.routers.vnovel.entrypoints=web"
      - "traefik.http.routers.vnovel.service=vnovel"
      # https
      - "traefik.http.routers.vnovel-secure.rule=Host(`vnovel-<hostname>.local`)"
      - "traefik.http.routers.vnovel-secure.entrypoints=websecure"
      - "traefik.http.routers.vnovel-secure.tls=true"
      - "traefik.http.routers.vnovel-secure.service=vnovel"
      - "traefik.http.services.vnovel.loadbalancer.server.port=5173"
    networks:
      - storage-services
    restart: unless-stopped
EOF
}

# storysite-service working
block_app_storysite() {
  cat <<'EOF'
  storysite-service:
    image: amitkshirsagar13/storysite-service:latest
    container_name: storysite-service
    ports:
      - "5000:5000"
    volumes:
      - /home/shared/apps/story-site/data:/app/data
      - /home/shared/apps/story-site/config:/app/config
      - <MEDIASTORAGE>/storage/xos/x-linux/pics/acts:/app/actress
      - /var/log/storysite-service:/app/logs
    environment:
      - PORT=5000
      - DATA_DIR=/app/data
      - CONFIG_PATH=/app/config/config.yml
      - EMBEDDING_BACKEND=ollama
      - OLLAMA_EMBED_ENDPOINT=http://192.168.12.222:11434
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # http
      - "traefik.http.routers.storysite.rule=Host(`storysite-<hostname>.local`)"
      - "traefik.http.routers.storysite.entrypoints=web"
      - "traefik.http.routers.storysite.service=storysite"
      # https
      - "traefik.http.routers.storysite-secure.rule=Host(`storysite-<hostname>.local`)"
      - "traefik.http.routers.storysite-secure.entrypoints=websecure"
      - "traefik.http.routers.storysite-secure.tls=true"
      - "traefik.http.routers.storysite-secure.service=storysite"
      - "traefik.http.services.storysite.loadbalancer.server.port=5000"
    networks:
      - storage-services
    restart: always
EOF
}

block_app_media_indexer() {
  cat <<'EOF'
  media-indexer:
    image: amitkshirsagar13/media-indexer:latest
    container_name: media_indexer
    extra_hosts:
      - "host.docker.internal:host-gateway"
      - "<hostname>.local:192.168.12.111"
      - "minis.local:192.168.12.199"
    ports:
      - "2345:2345"
    volumes:
      # Mount configuration
      - /home/shared/services/apps/media-indexer/media-indexer.yml:/app/config.yml
      # Mount external yt-dlp binary and folder
      - /usr/local/bin/yt-dlp:/usr/local/bin/yt-dlp:ro
      - /home/shared/storage/docker-data/media-indexer/vectordb:/app/data
      - <MEDIACRUCIAL-X6>/ShareMe/media/songs/target:/app/ytdlp
      - <MEDIACRUCIAL-X6>/ShareMe/media/songs/target/cookies-zbox.txt:/app/cookies/yt_cookies.txt:ro
      # Mount external media directories under /media/<mount_name>
      - <MEDIACRUCIAL-X6>/ShareMe/media/songs/target:/media/storage/songs
      - <MEDIACRUCIAL-X6>/ShareMe/media/serials/TV Shows:/media/storage/shows
    environment:
      - PYTHONUNBUFFERED=1
      - STRATA_API_KEY=sk-strata-S92uxptyX8S3V6Kd9BAAi6b8ZA5NCL8N
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # http
      - "traefik.http.routers.media-indexer.rule=Host(`media-indexer-<hostname>.local`)"
      - "traefik.http.routers.media-indexer.entrypoints=web"
      - "traefik.http.routers.media-indexer.service=media-indexer"
      # https
      - "traefik.http.routers.media-indexer-secure.rule=Host(`media-indexer-<hostname>.local`)"
      - "traefik.http.routers.media-indexer-secure.entrypoints=websecure"
      - "traefik.http.routers.media-indexer-secure.tls=true"
      - "traefik.http.routers.media-indexer-secure.service=media-indexer"
      - "traefik.http.services.media-indexer.loadbalancer.server.port=2345"
    networks:
      - storage-services
    restart: unless-stopped
EOF
}

block_app_caption_extractor() {
  cat <<'EOF'
  caption-extractor:
    container_name: caption-extractor
    image: amitkshirsagar13/caption-extractor:latest
    # Tell Podman to bind the CDI GPU layer into the container namespace
    devices:
      - "nvidia.com/gpu=all"
    security_opt:
      - "label=disable"
    environment:
      - PIXTOR_JOBS_DIR=/app/data/.jobs
      - NVIDIA_VISIBLE_DEVICES=all
      - NVIDIA_DRIVER_CAPABILITIES=compute,utility
    ports:
      - "127.0.0.1:8000:8000"
    labels:
      - "traefik.enable=true"
      - "traefik.docker.network=storage-services"
      # http
      - "traefik.http.routers.caption-extractor.rule=Host(`caption-extractor-<hostname>.local`)"
      - "traefik.http.routers.caption-extractor.entrypoints=web"
      - "traefik.http.routers.caption-extractor.service=caption-extractor"
      # https
      - "traefik.http.routers.caption-extractor-secure.rule=Host(`caption-extractor-<hostname>.local`)"
      - "traefik.http.routers.caption-extractor-secure.entrypoints=websecure"
      - "traefik.http.routers.caption-extractor-secure.tls=true"
      - "traefik.http.routers.caption-extractor-secure.service=caption-extractor"
      - "traefik.http.services.caption-extractor.loadbalancer.server.port=8000"
    extra_hosts:
      - "host.docker.internal:host-gateway"
    volumes:
      - /media/data/xos:/media/data
      - /home/shared/services/caption-extractor/jobs:/app/data/.jobs
      - /home/shared/services/caption-extractor/config.yml:/app/config.yml:ro
      - /var/log/caption-extractor:/app/logs
    networks:
      - storage-services
    restart: always
EOF
}

emit_app_block() {
  case "$1" in
    devopsnextgenx-profile) block_app_devopsnextgenx_profile ;;
    cmd-mcp-framework)      block_app_cmd_mcp_framework ;;
    pixtor-app)             block_app_pixtor ;;
    vnovel-writer)          block_app_vnovel ;;
    storysite-service)      block_app_storysite ;;
    media-indexer)          block_app_media_indexer ;;
    caption-extractor)      block_app_caption_extractor ;;
    *) err "Unknown app service: $1"; return 1 ;;
  esac
}

# ---- banner ------------------------------------------------------------------
title "generate-docker-compose for host '$HOST'"
if $IS_ZBOX; then
  info "mode: zbox - full infra (traefik + databases) and all app services"
else
  info "mode: non-zbox - traefik/traefik-default only on infra side, app services chosen interactively"
fi
info "media mounts: STORAGE=$MEDIA_STORAGE  CRUCIAL=$MEDIA_CRUCIAL"

# ---- service selection ------------------------------------------------------
DB_SERVICES=(redis mysql mongodb qdrant nats)
APP_SERVICES=(devopsnextgenx-profile cmd-mcp-framework pixtor-app vnovel-writer storysite-service media-indexer caption-extractor)

SELECTED_APP=()
if $IS_ZBOX; then
  # zbox: deploy every app service
  SELECTED_APP=("${APP_SERVICES[@]}")
elif $ALL_APPS; then
  SELECTED_APP=("${APP_SERVICES[@]}")
else
  title "Host '$HOST' is not zbox: choose which app services to include"
  ans=""
  read -rp "Include ALL app services? [y/N] " ans || true
  if [[ $ans =~ ^[yY] ]]; then
    SELECTED_APP=("${APP_SERVICES[@]}")
  else
    for svc in "${APP_SERVICES[@]}"; do
      ans=""
      read -rp "Include ${BOLD}${svc}${RST}? [y/N] " ans || true
      if [[ $ans =~ ^[yY] ]]; then
        SELECTED_APP+=("$svc")
        ok "selected: $svc"
      else
        info "skipped:  $svc"
      fi
    done
  fi
fi

# ---- file writing -----------------------------------------------------------
confirm_overwrite() {
  local f="$1"
  [ -e "$f" ] || return 0
  $FORCE && return 0
  local ans=""
  read -rp "${YELLOW}$f${RST} already exists. Overwrite? [y/N] " ans || true
  [[ $ans =~ ^[yY] ]] || return 1
  return 0
}

write_infra_file() {
  local services=(traefik-default traefik)
  $IS_ZBOX && services+=("${DB_SERVICES[@]}")
  local tmp="$INFRA_FILE.tmp.$$" first=1 svc
  {
    printf 'services:\n'
    for svc in "${services[@]}"; do
      [ $first -eq 1 ] || printf '\n'
      first=0
      emit_infra_block "$svc"
    done
    printf '\nnetworks:\n  storage-services:\n    name: storage-services\n'
  } | render > "$tmp"
  mv "$tmp" "$INFRA_FILE"
  ok "wrote ${INFRA_FILE#$SCRIPT_DIR/}  [${services[*]}]"
}

write_app_file() {
  local tmp="$APP_FILE.tmp.$$" first=1 svc
  {
    printf 'services:\n'
    for svc in "${SELECTED_APP[@]}"; do
      [ $first -eq 1 ] || printf '\n'
      first=0
      emit_app_block "$svc"
    done
    printf '\nnetworks:\n  storage-services:\n    name: storage-services\n    external: true\n'
  } | render > "$tmp"
  mv "$tmp" "$APP_FILE"
  ok "wrote ${APP_FILE#$SCRIPT_DIR/}  [${SELECTED_APP[*]}]"
}

validate_file() {
  local f="$1"
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    if docker compose -f "$f" config >/dev/null 2>&1; then
      ok "compose config valid: ${f#$SCRIPT_DIR/}"
    else
      warn "compose config check FAILED for ${f#$SCRIPT_DIR/}"
    fi
  else
    info "no docker compose found - skipped validation for ${f#$SCRIPT_DIR/}"
  fi
}

# ---- main ---------------------------------------------------------------------
if confirm_overwrite "$INFRA_FILE"; then
  write_infra_file
  validate_file "$INFRA_FILE"
else
  warn "skipped $INFRA_FILE (kept existing file)"
fi

if [ ${#SELECTED_APP[@]} -gt 0 ]; then
  if confirm_overwrite "$APP_FILE"; then
    write_app_file
    validate_file "$APP_FILE"
  else
    warn "skipped $APP_FILE (kept existing file)"
  fi
else
  warn "no app services selected - not writing ${APP_FILE#$SCRIPT_DIR/}"
fi

info "deploy infra-services first: it creates the storage-services network that app-services uses as external"

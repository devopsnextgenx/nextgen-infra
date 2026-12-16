# nextgen-infra

### Goal

- `nextgen-infra` is  project to manage multiple host machines on home lan.
- Networking is using T-Mobile router to connect and build lan
- `avahi-dns` to Enable register multiple domains for services to be accessible on port 80/443
- `traefik` is used to serve as proxy and enable service discovery dynamically and proxy service calls to route app/service domain urls to containers.

## Infrastructure

### podman
- Use podman containers to run all services/apps
- podman need to use common storage location for storing images/containers to avoid duplicating files
- Enable rootless access to run podman containers

### traefik proxy/router/service discovery

- Under `stack/infra-services` we will be installing traefik service.
- Use host deployed `plex` and `jellyfin` services instead of podman installed service.
- Use `traefik-default` to serve default content serving.

### database services

- mysql
- mongodb
- redis
- qdrant
- nats


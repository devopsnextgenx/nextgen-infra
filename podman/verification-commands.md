# Verification commands

```bash
# As root: populate the shared store
sudo podman-shared-pull docker.io/library/alpine:latest

# as a normal user (fresh login)
podman info --format '{{.Store.GraphRoot}}'            # /home/shared/common/containers/storage/<user>
podman info --format '{{json .Store.ImageStore}}'
podman images                                          # alpine appears as R/O
podman run --rm alpine id
ls -ld /home/shared/common/containers/storage/*        # 0700, owned per user
```

### Remove per user configuration

```bash
rm ~/.config/containers/storage.conf
```
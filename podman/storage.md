# storage layout

```
/etc/containers/
├── storage.conf                         # rootless_storage_path = .../storage/$UID
├── storage-shared-images.conf           # used only by podman-shared-pull
└── storage.conf.bak.<ts>

/home/shared/common/containers/          # root:nextgen-podman 0750
├── images/                              # shared RO image store (root:root 0755)
│   └── overlay/  overlay-images/  overlay-layers/
└── storage/                             # root:root 0711
    ├── 1001/                            # alice:alice 0700, private graphroot
    │   ├── overlay/  overlay-images/  overlay-layers/
    │   ├── overlay-containers/  volumes/  libpod/
    ├── 1002/                            # bob:bob 0700
    ├── alice -> 1001                    # admin convenience symlink (root-owned)
    └── bob   -> 1002
```
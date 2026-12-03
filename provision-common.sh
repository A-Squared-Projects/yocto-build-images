#!/bin/bash -x
#
# Host dependencies for a Yocto build, shared by every image this template
# produces - the Digital Ocean snapshot and the OCI container image alike.
#
# Nothing here may assume systemd, cloud-init, or a writable /etc/fstab: a
# container has none of them. Anything that does belongs in
# provision-droplet.sh.
#
# No repo credentials, ENCRYPT_AES_KEY/IV, or Spaces keys belong in this
# script or anywhere on the resulting image - those are injected at run time.

set -euo pipefail

BUILD_USER="builder"

# Mirrors oe-core's own documented essential-package set as of writing -
# verify against the current release's system-requirements page, it
# changes between Yocto versions.
YOCTO="\
    gawk wget git diffstat unzip texinfo gcc build-essential \
    chrpath socat cpio python3 python3-pip python3-pexpect xz-utils \
    debianutils iputils-ping python3-git python3-jinja2 python3-venv \
    file libacl1 liblz4-tool python3-subunit zstd \
"
# Not in oe-core's essential set, but needed often enough to belong here:
# python3-websockets is bitbake's client for a ws:// hash-equivalence server
# (BB_HASHSERVE_UPSTREAM; see "Target sstate" in README.md), and
# libncurses-dev is what `bitbake -c menuconfig` and devshell's ncurses
# tools build against.
YOCTO_EXTRA="\
    python3-websockets \
    libncurses-dev \
"
LOCAL="\
    rclone \
    jq \
    curl ca-certificates \
"

# nfs-common is only useful where the shared cache is an NFS mount, which is
# the droplet case; a container gets its cache bind-mounted from the host.
[ "${PROVISION_TARGET:-droplet}" = "droplet" ] && LOCAL="${LOCAL} nfs-common"

# On an arm64 host (Apple silicon, an arm64 droplet), x86-64 binaries a build
# downloads prebuilt - an external toolchain, a vendor tool - run under qemu
# user emulation, given amd64 libraries to load. /etc/qemu-binfmt/x86_64 is
# where qemu-user looks for them.
[ "$(uname -m)" = "aarch64" ] &&
    LOCAL="${LOCAL} qemu-user-binfmt libc6-amd64-cross libstdc++6-amd64-cross"

# A system user unless told otherwise. With BUILD_UID/BUILD_GID it matches
# whoever else touches the shared caches - on a Mac, the Lima user - so files
# moving between the two keep their owner. ubuntu:24.04's own `ubuntu` user
# holds 1000:1000, which is Lima's gid, so it is removed when it is in the way.
if [ -n "${BUILD_UID:-}" ]; then
    gid=${BUILD_GID:-$BUILD_UID}
    if getent passwd ubuntu >/dev/null &&
       { [ "$(id -u ubuntu)" = "$BUILD_UID" ] || [ "$(id -g ubuntu)" = "$gid" ]; }; then
        userdel --remove ubuntu
    fi
    getent group "$gid" >/dev/null || groupadd --gid "$gid" "${BUILD_USER}"
    useradd --uid "$BUILD_UID" --gid "$gid" --shell /bin/bash --create-home "${BUILD_USER}"
else
    useradd --system --shell /bin/bash --create-home "${BUILD_USER}"
fi

DEBIAN_FRONTEND=noninteractive apt-get update
DEBIAN_FRONTEND=noninteractive apt-get remove -y --purge unattended-upgrades snapd || true
DEBIAN_FRONTEND=noninteractive apt-get autoremove -y --purge
DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y
DEBIAN_FRONTEND=noninteractive apt-get install -y ${YOCTO} ${YOCTO_EXTRA} ${LOCAL}

if [ -d /usr/x86_64-linux-gnu ]; then
    mkdir -p /etc/qemu-binfmt
    ln -nsf /usr/x86_64-linux-gnu /etc/qemu-binfmt/x86_64
fi

# bitbake refuses to run under a shell whose locale cannot represent UTF-8,
# and the stock container image ships no locale at all. Harmless on the
# droplet, which already has one.
DEBIAN_FRONTEND=noninteractive apt-get install -y locales
locale-gen en_US.UTF-8

# bitbake-setup is run with uvx (`uvx bitbake-setup ...`): it is published on
# PyPI rather than packaged, and uv runs it without a system-wide pip install,
# which Ubuntu 24.04 refuses anyway (PEP 668).
curl -LsSf https://astral.sh/uv/install.sh | env UV_INSTALL_DIR=/usr/local/bin UV_NO_MODIFY_PATH=1 sh

# Cargo's built-in git fetcher ignores git's own configuration - insteadOf
# rewrites, credential helpers, proxies - so Rust recipes with git
# dependencies behind anything but an anonymous https URL fail. Have it use
# the git CLI instead.
install -d -o "${BUILD_USER}" -g "$(id -g "${BUILD_USER}")" "/home/${BUILD_USER}/.cargo"
install -m0644 -o "${BUILD_USER}" -g "$(id -g "${BUILD_USER}")" /dev/stdin "/home/${BUILD_USER}/.cargo/config.toml" <<'CARGO'
[net]
git-fetch-with-cli = true
CARGO

DEBIAN_FRONTEND=noninteractive apt-get -y clean
rm -rf /var/lib/apt/lists/* /var/lib/update-manager /var/log/unattended-upgrades /var/lib/update-notifier

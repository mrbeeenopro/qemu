ARG QEMU_VERSION=10.2.4

FROM debian:trixie-slim AS builder

ARG QEMU_VERSION
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    meson \
    ninja-build \
    pkg-config \
    python3 \
    python3-venv \
    bison \
    flex \
    ca-certificates \
    curl \
    xz-utils \
    libglib2.0-dev \
    libpixman-1-dev \
    zlib1g-dev \
    libslirp-dev \
    libaio-dev \
    liburing-dev \
    libjpeg62-turbo-dev \
    nettle-dev \
    libepoxy-dev \
    libvirglrenderer-dev \
    libgbm-dev \
    libegl-dev \
    libdrm-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN curl -fsSL "https://download.qemu.org/qemu-${QEMU_VERSION}.tar.xz" -o qemu.tar.xz \
    && tar -xf qemu.tar.xz --strip-components=1 \
    && rm -f qemu.tar.xz

RUN ./configure \
    --prefix=/usr/local \
    --target-list=x86_64-softmmu \
    --extra-cflags="-O3 -flto" \
    --extra-ldflags="-flto" \
    --enable-kvm \
    --enable-tcg \
    --enable-slirp \
    --enable-vnc \
    --enable-vnc-jpeg \
    --enable-nettle \
    --enable-linux-aio \
    --enable-linux-io-uring \
    --enable-opengl \
    --enable-virglrenderer \
    --enable-tools \
    --disable-werror \
    --disable-docs \
    --disable-guest-agent \
    --disable-user \
    --disable-gtk \
    --disable-sdl \
    --disable-spice \
    --disable-curses \
    --disable-curl \
    --disable-rbd \
    --disable-glusterfs \
    --disable-libiscsi \
    --disable-libnfs \
    --disable-libssh \
    --disable-xen \
    --disable-capstone \
    --disable-brlapi \
    --disable-libusb \
    --disable-usb-redir \
    --disable-smartcard \
    --disable-lzo \
    --disable-snappy \
    --disable-bzip2 \
    --disable-lzfse \
    --disable-zstd \
    --disable-seccomp \
    --disable-vde \
    --disable-vhost-net \
    --disable-vhost-user \
    --disable-tpm \
    --disable-numa \
    --disable-fdt \
    --disable-qom-cast-debug \
    --disable-debug-info \
    --audio-drv-list=

RUN DESTDIR=/out ninja -C build install \
    && strip --strip-unneeded /out/usr/local/bin/qemu-system-x86_64 /out/usr/local/bin/qemu-img \
    && mkdir -p /out-firmware/qemu \
    && for f in \
        bios.bin \
        bios-256k.bin \
        vgabios-stdvga.bin \
        vgabios-virtio.bin \
        efi-virtio.rom \
        kvmvapic.bin \
        linuxboot_dma.bin \
        pvh.bin \
        pxe-virtio.rom; do \
        [ -f "/out/usr/local/share/qemu/${f}" ] && cp -a "/out/usr/local/share/qemu/${f}" /out-firmware/qemu/; \
    done \
    && [ -d /out/usr/local/share/qemu/keymaps ] && cp -a /out/usr/local/share/qemu/keymaps /out-firmware/qemu/

FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    libglib2.0-0t64 \
    libpixman-1-0 \
    zlib1g \
    libslirp0 \
    libaio1t64 \
    liburing2 \
    libjpeg62-turbo \
    libnettle8t64 \
    libepoxy0 \
    libvirglrenderer1 \
    libgbm1 \
    libegl1 \
    libgl1-mesa-dri \
    libdrm2 \
    netcat-openbsd \
    ca-certificates \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /out/usr/local/bin/qemu-system-x86_64 /out/usr/local/bin/qemu-img /usr/local/bin/
COPY --from=builder /out-firmware/qemu /usr/local/share/qemu
COPY --chmod=755 entrypoint.sh /entrypoint.sh

RUN useradd -m -d /home/container container

USER container
WORKDIR /home/container

CMD ["/bin/bash", "/entrypoint.sh"]

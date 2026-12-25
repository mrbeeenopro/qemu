ARG QEMU_VERSION=11.2.0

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
    libcap-ng-dev \
    libattr1-dev \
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
    --enable-vhost-kernel \
    --enable-vhost-net \
    --enable-vhost-user \
    --enable-vhost-crypto \
    --enable-vhost-vdpa \
    --enable-vhost-user-blk-server \
    --enable-virtfs \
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
        bios-256k.bin \
        bios-microvm.bin \
        qboot.rom \
        vgabios.bin \
        vgabios-stdvga.bin \
        vgabios-virtio.bin \
        vgabios-cirrus.bin \
        vgabios-bochs-display.bin \
        vgabios-ramfb.bin \
        vgabios-vmware.bin \
        vgabios-qxl.bin \
        vgabios-ati.bin \
        efi-virtio.rom \
        efi-e1000.rom \
        efi-e1000e.rom \
        efi-rtl8139.rom \
        efi-vmxnet3.rom \
        pxe-virtio.rom \
        pxe-e1000.rom \
        pxe-rtl8139.rom \
        kvmvapic.bin \
        linuxboot.bin \
        linuxboot_dma.bin \
        multiboot.bin \
        multiboot_dma.bin \
        pvh.bin; do \
        cp -a "/out/usr/local/share/qemu/${f}" /out-firmware/qemu/; \
    done \
    && ln -sf bios-256k.bin /out-firmware/qemu/bios.bin \
    && cp -a /out/usr/local/share/qemu/keymaps /out-firmware/qemu/

FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive
ENV MALLOC_ARENA_MAX=2 \
    MALLOC_TRIM_THRESHOLD_=131072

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
    libcap-ng0 \
    libattr1 \
    netcat-openbsd \
    ca-certificates \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

COPY --from=builder /out/usr/local/bin/qemu-system-x86_64 /out/usr/local/bin/qemu-img /usr/local/bin/
COPY --from=builder /out-firmware/qemu /usr/local/share/qemu
RUN ln -sfn /usr/local/share/qemu /usr/share/qemu \
    && ln -sfn /usr/local/share/qemu /usr/share/seabios
COPY --chmod=755 entrypoint.sh /entrypoint.sh

RUN useradd -m -d /home/container container

USER container
WORKDIR /home/container

CMD ["/bin/bash", "/entrypoint.sh"]
# ok

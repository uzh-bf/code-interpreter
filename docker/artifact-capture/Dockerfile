# Standalone pilot target. The normal CodeAPI image build does not consume it.
FROM debian:bookworm-slim@sha256:e67eeead736ff7bbe258ef088bff683635c561b1fcfefad0806c1df4ab49ce0e AS base
FROM base AS guest
RUN apt-get update && apt-get install -y --no-install-recommends \
    chromium-headless-shell webp fonts-liberation busybox util-linux python3 && rm -rf /var/lib/apt/lists/*
COPY --chmod=0555 docker/artifact-capture/guest.sh /usr/local/bin/artifact-capture
COPY --chmod=0444 docker/artifact-capture/bundle.py /usr/local/lib/artifact-bundle.py

FROM base AS disk
RUN apt-get update && apt-get install -y --no-install-recommends e2fsprogs && rm -rf /var/lib/apt/lists/*
COPY --from=guest / /guest/
COPY docker/build-rootfs-image.sh /build-rootfs-image.sh
RUN bash /build-rootfs-image.sh /guest /rootfs.img

FROM base AS kernel
ARG TARGETARCH
RUN apt-get update && apt-get install -y --no-install-recommends \
    initramfs-tools busybox "linux-image-cloud-${TARGETARCH}" && \
    kernel_version="$(ls /lib/modules)" && \
    printf '%s\n' virtio_pci virtio_blk virtio_rng ext4 >> /etc/initramfs-tools/modules && \
    mkinitramfs -o /capture-initrd "$kernel_version" && cp "/boot/vmlinuz-$kernel_version" /capture-kernel

FROM base
ARG TARGETARCH
RUN case "$TARGETARCH" in amd64) package=qemu-system-x86 ;; arm64) package=qemu-system-arm ;; *) exit 1 ;; esac && \
    apt-get update && apt-get install -y --no-install-recommends "$package" python3-pil && rm -rf /var/lib/apt/lists/*
COPY --from=kernel /capture-kernel /capture-initrd /opt/capture/
COPY --from=disk /rootfs.img /opt/capture/rootfs.img
COPY --chmod=0555 docker/artifact-capture/capture.py /usr/local/bin/capture
USER 65534:65534
ENTRYPOINT ["/usr/local/bin/capture"]

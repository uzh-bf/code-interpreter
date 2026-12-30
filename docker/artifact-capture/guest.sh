#!/bin/sh
set -eu
if [ "$$" -eq 1 ]; then
    # Only the trusted guest supervisor can access either block device or the console.
    mountpoint -q /proc || mount -t proc proc /proc
    mountpoint -q /sys || mount -t sysfs sysfs /sys
    mount -t tmpfs -o size=96M,nosuid,nodev,mode=1777 tmpfs /tmp
    mkdir -p /dev/shm
    mount -t tmpfs -o size=32M,nosuid,nodev,mode=1777 tmpfs /dev/shm
    if [ "$(ls /sys/class/net)" = lo ] && [ ! -e /dev/vsock ] && [ -b /dev/vdb ] &&
        [ "$(cat /sys/block/vda/ro)" = 1 ] && [ "$(cat /sys/block/vdb/ro)" = 1 ] &&
        ! grep -zq '^CAPTURE_TEST_CANARY=' /proc/1/environ; then
        echo "CAPTURE-READY $(cut -d' ' -f1 /proc/uptime)"
        header=$(head -c 9 /dev/vdb)
        case "$header" in
            H*) mode=html; limit=100000 ;;
            B*) mode=bundle; limit=10000000; /bin/busybox ip link set lo up ;;
            *) exit 1 ;;
        esac
        size=${header#?}
        case "$size" in *[!0-9]*|'') exit 1 ;; esac
        [ "${#size}" -eq 8 ]
        [ "$size" -gt 0 ]
        [ "$size" -le "$limit" ]
        dd if=/dev/vdb bs=64K iflag=skip_bytes,count_bytes skip=9 count="$size" status=none > /tmp/source
        [ "$(wc -c < /tmp/source)" -eq "$size" ]
        chmod 0444 /tmp/source
        echo "CAPTURE-INPUT $(cut -d' ' -f1 /proc/uptime)"
        # V8 on x86 reserves a sparse code range larger than the guest's commit
        # allowance. Physical memory is still bounded by the VM's 512 MiB.
        echo 1 > /proc/sys/vm/overcommit_memory
        if setpriv --reuid=nobody --regid=nogroup --clear-groups --no-new-privs \
            /usr/bin/env -i HOME=/tmp PATH=/usr/bin:/bin LANG=C.UTF-8 \
            /usr/local/bin/artifact-capture "$mode" >/dev/null 2>&1; then
            echo "CAPTURE-RENDERED $(cut -d' ' -f1 /proc/uptime)"
            [ -f /tmp/capture.webp ]
            [ ! -L /tmp/capture.webp ]
            size=$(wc -c < /tmp/capture.webp)
            if [ "$size" -gt 0 ] && [ "$size" -le 1048576 ]; then
                printf '\nCAPTURE-WEBP '
                base64 -w0 /tmp/capture.webp
                printf '\n'
            fi
        fi
    fi
    echo "CAPTURE-EXIT $(cut -d' ' -f1 /proc/uptime)"
    # QEMU exits on reset (-no-reboot), independent of guest ACPI poweroff support.
    exec /bin/busybox reboot -f
fi

# The renderer is invoked with a clean environment and no service credentials.
[ "$(id -u)" = 65534 ]
[ ! -e /var/run/secrets/kubernetes.io/serviceaccount/token ]
[ ! -S /var/run/docker.sock ]
[ -z "${CAPTURE_TEST_CANARY+x}" ]
umask 077
mode=$1
set -- /usr/bin/chromium-headless-shell --no-sandbox --disable-gpu --disable-dev-shm-usage \
    --disable-software-rasterizer --no-first-run --disable-background-networking --hide-scrollbars --user-data-dir=/tmp/profile \
    --window-size=840,720 --virtual-time-budget=1500 \
    --screenshot=/tmp/capture.png
if [ "$mode" = bundle ]; then
    /usr/bin/python3 -I /usr/local/lib/artifact-bundle.py "$@"
else
    {
        printf '%s' '<!doctype html><style>*{margin:0;border:0}iframe{width:100vw;height:100vh}</style><iframe sandbox="allow-scripts" src="data:text/html;charset=utf-8;base64,'
        base64 -w0 /tmp/source
        printf '%s' '"></iframe>'
    } > /tmp/frame.html
    "$@" file:///tmp/frame.html
fi
/usr/bin/cwebp -quiet -resize 640 0 -q 78 /tmp/capture.png -o /tmp/capture.webp

#!/usr/bin/python3
"""Boot one disposable guest and return only a validated screenshot."""

import argparse
import base64
import io
import os
import platform
import re
import subprocess
import sys
import tempfile

from PIL import Image


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--local-emulation", action="store_true")
    args = parser.parse_args()
    source = sys.stdin.buffer.read(100001)
    if not 0 < len(source) <= 100000:
        parser.error("expected 1 to 100000 bytes of HTML")
    arch = platform.machine()
    machine, console = {"aarch64": ("virt", "ttyAMA0"), "x86_64": ("q35", "ttyS0")}[
        arch
    ]
    accel = "tcg,tb-size=48" if args.local_emulation else "kvm"
    cpu = "max" if args.local_emulation else "host"
    timeout = 120 if args.local_emulation else 20
    with tempfile.TemporaryDirectory() as scratch:
        payload = f"{len(source):06d}".encode("ascii") + source
        source_path = os.path.join(scratch, "source.raw")
        with open(source_path, "wb") as stream:
            stream.write(payload.ljust((len(payload) + 511) // 512 * 512, b"\0"))
        command = [
            "/usr/bin/timeout",
            "--signal=KILL",
            str(timeout),
            f"/usr/bin/qemu-system-{arch}",
            "-no-user-config",
            "-nodefaults",
            "-object",
            "rng-random,id=entropy,filename=/dev/urandom",
            "-device",
            "virtio-rng-pci,rng=entropy",
            "-machine",
            machine,
            "-accel",
            accel,
            "-cpu",
            cpu,
            "-smp",
            "1",
            "-m",
            "512",
            "-display",
            "none",
            "-monitor",
            "none",
            "-nic",
            "none",
            "-serial",
            "stdio",
            "-no-reboot",
            "-kernel",
            "/opt/capture/capture-kernel",
            "-initrd",
            "/opt/capture/capture-initrd",
            "-append",
            f"console={console},115200 root=/dev/vda ro rootfstype=ext4 init=/usr/local/bin/artifact-capture panic=1 noresume quiet",
            "-drive",
            "file=/opt/capture/rootfs.img,cache=none,format=raw,if=virtio,readonly=on",
            "-drive",
            f"file={source_path},format=raw,if=virtio,readonly=on",
        ]
        with subprocess.Popen(
            command,
            env={"PATH": "/usr/bin:/bin"},
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=sys.stderr.buffer,
        ) as proc:
            output = proc.stdout.read(1500001)
            if len(output) > 1500000:
                proc.stdout.close()
                raise ValueError("guest output exceeded limit")
            stages = re.findall(
                rb"^CAPTURE-(READY|INPUT|RENDERED|EXIT) ([0-9]{1,3}[.][0-9]{2})\r?$",
                output,
                re.MULTILINE,
            )
            for stage, uptime in stages[:4]:
                print(
                    f"Guest {stage.decode().lower()} at {uptime.decode()}s",
                    file=sys.stderr,
                )
            if proc.wait() != 0:
                for name, value in re.findall(
                    rb"^CAPTURE-(ENTROPY|MEMORY|BROWSERS) ([0-9]{1,8})\r?$",
                    output,
                    re.MULTILINE,
                )[:3]:
                    print(
                        f"Guest {name.decode().lower()}: {value.decode()}",
                        file=sys.stderr,
                    )
                raise RuntimeError("guest failed or exceeded time limit")
        frames = [
            line[13:]
            for line in output.splitlines()
            if line.startswith(b"CAPTURE-WEBP ")
        ]
        if len(frames) != 1:
            raise ValueError("guest did not return one capture")
        webp = base64.b64decode(frames[0], validate=True)
        if len(webp) > 1048576:
            raise ValueError("image exceeded limit")
        with Image.open(io.BytesIO(webp), formats=["WEBP"]) as image:
            if image.size != (640, 549) or image.n_frames != 1:
                raise ValueError("unexpected capture dimensions or frame count")
            image.load()
        sys.stdout.buffer.write(webp)


if __name__ == "__main__":
    main()

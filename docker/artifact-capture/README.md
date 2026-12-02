# Offline artifact capture pilot

This standalone image runs a single HTML document in Chromium inside a fresh Linux VM. It reuses CodeAPI's ext4 guest image builder. Build and select the image explicitly for capture. The shared sandbox worker, its libkrun launcher and the published image matrix are independent of this profile.

On a Linux host with KVM, from the repository root:

```sh
docker build -t artifact-capture:test -f docker/artifact-capture/Dockerfile .
docker/artifact-capture/test.sh artifact-capture:test

docker run --rm -i --device /dev/kvm --group-add "$(stat -c %g /dev/kvm)" \
  --network none --read-only --cap-drop ALL --security-opt no-new-privileges \
  --pids-limit 96 --cpus 1 --memory 850m \
  --tmpfs /tmp:rw,nosuid,nodev,noexec,size=2m \
  artifact-capture:test < revision.html > preview.webp
```

The default launcher requires KVM and limits VM execution to 20 seconds, one vCPU and 512 MiB of guest RAM. For a local functional test on a host without KVM, pass `--local-emulation` to the test script or image. Emulation has a separate 120-second timeout. The container's memory limit also covers the VMM. Build for the host architecture.

The caller supplies one UTF-8 HTML revision on stdin (1–100,000 bytes). The launcher's fixed hardware configuration provides two read-only raw disks: the guest OS and that revision. It creates no NIC, vsock, host filesystem share or host port. QEMU runs with an explicit environment containing only PATH. The guest checks its interfaces before rendering. It launches Chromium with an empty browser profile, a clean environment, a non-root UID and no new privileges. Chromium's own sandbox is disabled inside this disposable VM. The VM and the outer container are the isolation boundaries. HTML runs inside an opaque-origin iframe. No key, storage connection or Kubernetes API token is needed for capture.

Only after a successful guest shutdown does the launcher decode the bounded console response, validate one 640 × 549 WebP and write it to stdout. Treat a nonzero exit or an incomplete image as a failed capture. A trusted caller should hash the source, bound concurrent launches, and store the output against the same source digest. This PR contains the capture profile and its test. Staging placement, authorized source lookup and persistence belong to the calling service.

The PR test uses a synthetic host-only sentinel and checks two pixel values produced by JavaScript after the VM exits. The functional test can run offline after the image is built. It needs no model call.

# Offline artifact capture pilot

This standalone image renders one self-contained HTML page or one built React
artifact to a 640 × 549 WebP image. Each request boots a fresh Linux VM. The image
is independent of the shared sandbox worker and the published image matrix.

## Capture a revision

On a Linux host with KVM, build the image from the repository root.

```sh
docker build -t artifact-capture:test -f docker/artifact-capture/Dockerfile .

capture() {
  docker run --rm -i --device /dev/kvm --group-add "$(stat -c %g /dev/kvm)" \
    --network none --read-only --cap-drop ALL --security-opt no-new-privileges \
    --pids-limit 96 --cpus 1 --memory 850m \
    --tmpfs /tmp:rw,nosuid,nodev,noexec,size=16m \
    artifact-capture:test "$@"
}

capture < revision.html > page.webp
capture --bundle < output.json > react.webp
```

Raw HTML mode accepts 1 to 100,000 UTF-8 bytes, including inline scripts and styles.
For React, supply the complete JSON result from
[artifact-build](https://github.com/LibreChat-AI/code-interpreter/tree/v1.29.18/docker/artifact-runtime).
The entry page alone references scripts, styles and assets the browser needs.
Keep the source digest and capture together. Discard the output on any nonzero
exit. The caller owns authorization, concurrency limits and persistence.

The bundle reader accepts a successful build with a 16-digit hexadecimal
toolchain ID, entry `index.html`, text files `index.html`, `index.js` and
`index.css`, and optional text or base64 files under `assets/`. The JSON and the sum of decoded file sizes each have a
10,000,000-byte limit. A bundle can contain up to 256 files, with at most
512 UTF-8 bytes per path. Paths must be unique, relative and normalized. Control characters,
backslashes, percent signs, query strings and fragments in file names are
rejected. Only the guest parses JSON. It serves files from memory over its
own loopback interface, with no filesystem extraction or host port.

In bundle mode, the guest checks that the entry page loaded its script and
stylesheet, the React root received content, and the browser reported no resource or script
failure during capture. A page can deliberately misreport its state. Treat
the result as untrusted pixels. The capture samples the first 1.5 seconds of
browser virtual time. Remote resources are unavailable.

## Isolation

The default KVM deadline is 20 seconds. Local CPU emulation uses a separate
120-second deadline. The VM has one vCPU, 512 MiB of RAM, read-only OS and
input disks, and no NIC, vsock or host filesystem share. Chromium runs as a
non-root user with a clean environment and a new profile. Its own sandbox is
disabled inside the VM. The disposable VM and outer container provide isolation.
Both modes render in an opaque-origin iframe with scripts allowed. The launcher
validates a single WebP of at most 1 MiB after guest shutdown.

## Verification

Run `docker/artifact-capture/test.sh artifact-capture:test` for the scripted
HTML check. Add `--local-emulation` as the second argument without KVM.
Set `ARTIFACT_BUILDER_IMAGE` to the locally built image from the
[CI recipe](../../.github/workflows/test-artifact-capture.yml) to also test
React, imported assets and broken bundles. The tests run offline after both
images are built. Verify input validation with
`python3 -m unittest discover -s docker/artifact-capture`.

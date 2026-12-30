# Capture a built React artifact in the offline guest

## Approval summary

The user approved this executable batch for the existing screenshot pilot.
A React build contains a page, JavaScript, CSS and optional assets. Capturing
the page by itself can return a blank image. Add an explicit `--bundle`
input mode that consumes the builder's complete successful JSON result.
Keep the existing self-contained HTML interface and WebP output. Update the
storage ACL job from macOS 14 to macOS 15 without changing its test selection.

The main session owns the draft on `rs/artifact-capture-profile` against
`main`. The companion upgrade supplies the reference builder, but this draft
remains independently buildable. Success means both input modes render their
expected pixels inside a disposable VM, malformed or broken bundles produce no
image, and the draft workflows exercise both the capture image and the macOS
check. This approval covers source, tests, review, ordinary branch pushes and
draft updates. It excludes merging into main, publication, deployment and live
service access. The optional profile has no callers in the shared worker.

## Execution details

| Product primitive | Disposition | Contract | Evidence |
| --- | --- | --- | --- |
| Artifact revision | Extend | One immutable build supplied on stdin, or the original raw HTML | Builder output and validation cases |
| Capture | Reuse | One bounded 640 × 549 WebP after guest exit | Browser pixel assertions |
| Isolation | Reuse | No external interface, host share, storage credential or API endpoint | Read-only disks, clean launch and guest checks |

### Test portfolio

- Extend the shell test and KVM workflow for the existing HTML image and a
  real build with CSS, script and imported assets from the pinned upstream
  builder. Verify distinct rendered regions. Also run under ARM64 emulation.
- Add focused tests in `docker/artifact-capture/test_bundle.py` for document
  structure, duplicate keys and paths, size bounds, encodings and missing
  resources. Exercise a broken script through the browser and require failure
  with empty stdout.
- Reuse the existing ACL and containment suite on a supported runner.
  The pilot has no new application UI or deployment surface.

### Sequence and constraints

1. In `.github/workflows/ci.yml` move only the ACL job to `macos-15`.
   In `docker/artifact-capture/`, extend `capture.py` and `guest.sh` to
   carry the selected input type and length on the read-only disk. Keep
   the 100,000-byte limit for raw HTML and allow up to 10,000,000 bytes for bundles.
   Use 16 MiB of outer temporary storage for bundle input. Keep CPU, memory,
   output, timeout and no-network boundaries.
2. Add `bundle.py` to the guest image via its Dockerfile. After dropping
   privileges, accept a successful build with a toolchain ID, entry
   `index.html`, required `index.js` and `index.css`, and optional files
   under `assets/`. Require unique normalized relative paths of at most
   512 UTF-8 bytes, at most 256 files, and at most 10,000,000 bytes decoded
   per file and in total. Reject ambiguous or malformed input. Never extract
   supplied paths to disk. The browser reads an in-memory file map through
   guest loopback only. Serve the entry inside an opaque sandboxed iframe.
   Allow anonymous cross-origin script and asset fetches from the opaque iframe to this map.
3. Observe the root after load, reject script or resource errors and require a
   positive render signal before returning any image. This signal only checks rendering.
   Treat the page as untrusted throughout. Keep the existing host
   image validation and deadline. Document both interfaces in the pilot README
   and extend `test.sh` and `.github/workflows/test-artifact-capture.yml`.
4. Inspect the diff, verify real rendered output, independently review the
   committed change and update the existing draft. On failure, fail closed,
   retain the last working input path and correct the affected branch.
   Revert by a normal follow-up commit if necessary. Keep both drafts.

## Progress

The independent plan critique identified input limits, URL resolution,
readiness and explicit test ownership. The clarified plan addresses all
four. The initial HTML-only implementation is the regression baseline.

The pilot now has separate input modes, a guest-only renderer and a pinned
builder fixture. The CI workflow checks real assets, missing resources,
a script exception and a script that never mounts the root. Hosted acceptance
and independent review apply to the complete candidate.

### Hosted service CI

The fork now runs the Linux suite and the isolated capture check by default.
This supersedes the automatic macOS check above. Keep its macOS 15 runner
and the optional Lambda jobs available through the full upstream option on
manual CI runs. Verify the selection on the draft and in a merge preview
with the upgrade. Revert the workflow edit on the branch if needed.

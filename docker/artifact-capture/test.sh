#!/usr/bin/env bash
set -euo pipefail
image=${1:?provide the locally built pilot image}
mode=()
device=()
case "${2:-}" in
  '') device=(--device /dev/kvm --group-add "$(stat -c %g /dev/kvm)") ;;
  --local-emulation) mode=(--local-emulation) ;;
  *) exit 2 ;;
esac
run=(docker run --rm -i --network none --read-only --cap-drop ALL
     --security-opt no-new-privileges --pids-limit 96 --cpus 1 --memory 850m
     --tmpfs '/tmp:rw,nosuid,nodev,noexec,size=16m')
capture() {
  "${run[@]}" "${device[@]}" --env CAPTURE_TEST_CANARY=synthetic-host-only "$image" "${mode[@]}" "$@"
}
verify_pixels() {
  "${run[@]}" --entrypoint /usr/bin/python3 "$image" -c '
import io, sys
from PIL import Image
with Image.open(io.BytesIO(sys.stdin.buffer.read()), formats=["WEBP"]) as im:
    assert im.size == (640, 549)
    colors = sys.argv[1:]
    for i, color in enumerate(colors):
        x = (2*i+1) * im.width // (2*len(colors))
        pixel = im.convert("RGB").getpixel((x, im.height//2))
        assert max(abs(a-b) for a,b in zip(pixel, bytes.fromhex(color))) <= 6, (x, pixel)
print("Guest produced the expected colors:", *colors)
' "$@"
}
printf '%s' '<style>*{margin:0}main{height:100vh}</style><main></main><script>document.querySelector("main").style.background="linear-gradient(90deg,#1122aa 50%,#33bb44 50%)"</script>' |
  capture | verify_pixels 1122aa 33bb44

if [[ -z "${ARTIFACT_BUILDER_IMAGE:-}" ]]; then
  echo "HTML only. Set ARTIFACT_BUILDER_IMAGE to exercise the React builder."
  exit 0
fi

# React supplies the structure. The left region uses CSS, the middle loads a
# binary import from JS and the right uses a text asset referenced by CSS.
scratch=$(mktemp -d)
bundle="$scratch/bundle.json"
trap 'rm -f "$bundle" "$scratch/broken.json" "$scratch/image" "$scratch/log"; rmdir "$scratch"' EXIT
docker run --rm -i --network none --read-only --tmpfs /tmp:rw,nosuid,nodev,size=64m \
  "$ARTIFACT_BUILDER_IMAGE" sh -ec '
    cat > /tmp/input.json
    bun build.ts /tmp/input.json /tmp/output.json
    cat /tmp/output.json
  ' > "$bundle" <<'JSON'
{
  "entry":"App.tsx",
  "files":[
    {"path":"App.tsx","content":"import './style.css'; import tile from './tiles/green.svg'; export default function App(){return <main><div/><img alt='' src={tile}/><section/></main>}"},
    {"path":"style.css","content":"body {margin:0} main {display:flex;width:100vw;height:100vh} main>* {flex:1 1 0;min-width:0;height:100%;object-fit:fill} main div {background:#1122aa} main section {background:url('./orange.svg') center/cover}"},
    {"path":"tiles/green.svg","content":"PHN2ZyB4bWxucz0iaHR0cDovL3d3dy53My5vcmcvMjAwMC9zdmciIHdpZHRoPSIxMCIgaGVpZ2h0PSIxMCI+PHJlY3Qgd2lkdGg9IjEwIiBoZWlnaHQ9IjEwIiBmaWxsPSIjMzNiYjQ0Ii8+PC9zdmc+","encoding":"base64"},
    {"path":"orange.svg","content":"<svg xmlns='http://www.w3.org/2000/svg' width='10' height='10'><rect width='10' height='10' fill='#ee8822'/></svg>"}
  ]
}
JSON
capture --bundle < "$bundle" | verify_pixels 1122aa 33bb44 ee8822

# A browser process can exit successfully after a JS error. Verify guest rejection,
# distinguishing the missing render from a failure to boot or start the container.
for broken in 'throw new Error()' 'void 0' missing-asset; do
  "${run[@]}" --entrypoint /usr/bin/python3 "$image" -c '
import json, sys
doc = json.load(sys.stdin)
if sys.argv[1] == "missing-asset":
    doc["files"] = [f for f in doc["files"] if f["path"] != "assets/orange.svg"]
else:
    next(f for f in doc["files"] if f["path"] == "index.js")["content"] = sys.argv[1]
json.dump(doc, sys.stdout)
' "$broken" < "$bundle" > "$scratch/broken.json"
  if capture --bundle < "$scratch/broken.json" > "$scratch/image" 2> "$scratch/log"; then
    echo "Broken script produced a capture" >&2
    exit 1
  fi
  test ! -s "$scratch/image"
  grep -q 'Guest input' "$scratch/log"
  grep -q 'Guest exit' "$scratch/log"
  grep -q 'guest did not return one capture' "$scratch/log"
  echo "Guest rejected an unrendered bundle."
done

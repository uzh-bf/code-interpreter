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
     --tmpfs '/tmp:rw,nosuid,nodev,noexec,size=2m')
# Verify source-dependent Javascript pixels after the guest and browser have exited.
# The synthetic sentinel is supplied to the outer container only.
printf '%s' '<style>*{margin:0}main{height:100vh}</style><main></main><script>document.querySelector("main").style.background="linear-gradient(90deg,#1122aa 50%,#33bb44 50%)"</script>' |
  "${run[@]}" "${device[@]}" --env CAPTURE_TEST_CANARY=synthetic-host-only "$image" "${mode[@]}" |
  "${run[@]}" --entrypoint /usr/bin/python3 "$image" -c '
import io, sys
from PIL import Image
with Image.open(io.BytesIO(sys.stdin.buffer.read()), formats=["WEBP"]) as im:
    assert im.size == (640, 549)
    for x, rgb in [(160, (17,34,170)), (480, (51,187,68))]:
        assert max(abs(a-b) for a,b in zip(im.convert("RGB").getpixel((x,275)),rgb)) <= 6
print("Guest produced both expected script-generated colors.")
'

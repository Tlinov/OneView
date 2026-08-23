#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
ACTION="${1:---verify}"
TARGET="${2:-$ROOT/Tests/OneViewTests/Fixtures}"

if [[ "$ACTION" == "--verify" ]]; then
    /usr/bin/python3 - "$ROOT" "$TARGET" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

root = Path(sys.argv[1])
target = Path(sys.argv[2])
manifest = json.loads((root / "Benchmarks/PresentationFidelityCorpus.json").read_bytes())
fixtures = manifest.get("binaryFixtures")
if not isinstance(fixtures, list) or not fixtures:
    raise ValueError("fidelity manifest has no binary fixture receipts")
for fixture in fixtures:
    if fixture.get("generator") != "scripts/generate-presentation-fidelity-fixtures.sh":
        raise ValueError("binary fixture has another generator owner")
    if fixture.get("generatorVersion") != 1 or fixture.get("license") != "CC0-1.0":
        raise ValueError("binary fixture source or license receipt is incomplete")
    license_path = root / fixture.get("licenseReceipt", "")
    license_hash = hashlib.sha256(license_path.read_bytes()).hexdigest()
    if license_hash != fixture.get("licenseReceiptSHA256"):
        raise ValueError("binary fixture license receipt differs from its manifest hash")
    source = fixture.get("sourceIdentity")
    if not isinstance(source, str) or len(source) < 24:
        raise ValueError("binary fixture has no deterministic source identity")
    path = target / fixture["file"]
    data = path.read_bytes()
    actual = hashlib.sha256(data).hexdigest()
    if actual != fixture.get("sha256"):
        raise ValueError(f"{fixture['file']} differs from its manifest receipt")
print("Presentation fidelity fixture receipts verified.")
PY
    exit 0
fi

require_version() {
    local command="$1"
    local expected="$2"
    local actual
    if [[ "${command:t}" == "avifgainmaputil" ]]; then
        actual="$($command 2>&1 || true)"
    else
        actual="$($command --version 2>&1 || true)"
    fi
    if [[ "$actual" != *"$expected"* ]]; then
        print -u2 "Fixture generator requires $command $expected; found: $actual"
        exit 1
    fi
}

require_version /opt/homebrew/bin/magick "ImageMagick 7.1.2-18"
require_version /opt/homebrew/bin/avifenc "Version: 1.4.2"
require_version /opt/homebrew/bin/avifgainmaputil "Version: 1.4.2"
require_version /opt/homebrew/bin/ffmpeg "ffmpeg version 8.1.1"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/oneview-fidelity-fixtures.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

/opt/homebrew/bin/magick \
    -size 40x24 xc:red -delay 9 \
    -size 40x24 xc:blue -delay 9 \
    -loop 0 -define webp:lossless=true \
    "$WORK/raster-fidelity-animated.webp"

/opt/homebrew/bin/magick \
    -size 96x64 'gradient:rgb(64,64,128)-rgb(255,255,255)' \
    -depth 16 "$WORK/raster-hlg-source.png"
/opt/homebrew/bin/avifenc \
    -s 8 -j 1 -q 90 -d 10 --cicp 9/18/9 \
    "$WORK/raster-hlg-source.png" \
    "$WORK/raster-fidelity-hlg.avif" >/dev/null

/opt/homebrew/bin/magick \
    -size 64x48 'gradient:rgb(32,32,64)-rgb(128,128,255)' \
    -colorspace sRGB "$WORK/gain-base.png"
/opt/homebrew/bin/magick \
    -size 64x48 'gradient:rgb(64,64,128)-rgb(255,255,255)' \
    -depth 16 -colorspace RGB "$WORK/gain-alternate.png"
/opt/homebrew/bin/avifgainmaputil combine \
    "$WORK/gain-base.png" \
    "$WORK/gain-alternate.png" \
    "$WORK/raster-fidelity-gain-map.avif" \
    --cicp-base 1/13/6 \
    --cicp-alternate 9/16/9 \
    --max-headroom 4 \
    -q 90 \
    --qgain-map 90 \
    --depth-gain-map 10 \
    -d 10 \
    -s 8 \
    -j 1 >/dev/null

cat > "$WORK/captions.srt" <<'EOF'
1
00:00:00,040 --> 00:00:00,180
OneView subtitle

EOF
/opt/homebrew/bin/ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i 'testsrc2=size=64x48:rate=25:duration=0.4' \
    -f lavfi -i 'sine=frequency=880:sample_rate=48000:duration=0.28' \
    -i "$WORK/captions.srt" \
    -filter:v "select='eq(n,0)+eq(n,1)+eq(n,4)',setpts='if(eq(N,0),0,if(eq(N,1),0.04/TB,0.16/TB))'" \
    -map 0:v -map 1:a -map 2:s \
    -fps_mode vfr \
    -c:v libx264 \
    -preset veryslow \
    -crf 18 \
    -pix_fmt yuv420p \
    -x264-params 'colorprim=bt709:transfer=bt709:colormatrix=bt709:threads=1' \
    -color_primaries bt709 \
    -color_trc bt709 \
    -colorspace bt709 \
    -c:a aac \
    -b:a 64k \
    -c:s mov_text \
    -movflags +faststart \
    -t 0.28 \
    "$WORK/video-sdr-base.mov"
/opt/homebrew/bin/ffmpeg -hide_banner -loglevel error -y \
    -display_rotation:v:0 90 \
    -i "$WORK/video-sdr-base.mov" \
    -map 0 \
    -c copy \
    "$WORK/video-fidelity-sdr-vfr-rotated-captioned.mov"

/opt/homebrew/bin/ffmpeg -hide_banner -loglevel error -y \
    -f lavfi -i 'testsrc2=size=64x48:rate=10:duration=0.3' \
    -vf format=yuv420p10le \
    -c:v libx265 \
    -preset veryslow \
    -x265-params 'lossless=1:log-level=error:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc:range=limited:pools=1:frame-threads=1' \
    -tag:v hvc1 \
    -color_primaries bt2020 \
    -color_trc arib-std-b67 \
    -colorspace bt2020nc \
    -an \
    -movflags +faststart \
    "$WORK/video-fidelity-hlg.mov"

FIXTURES=(
    raster-fidelity-animated.webp
    raster-fidelity-gain-map.avif
    raster-fidelity-hlg.avif
    video-fidelity-hlg.mov
    video-fidelity-sdr-vfr-rotated-captioned.mov
)

case "$ACTION" in
    --reproduce)
        for name in "${FIXTURES[@]}"; do
            expected="$(shasum -a 256 "$TARGET/$name" | awk '{print $1}')"
            actual="$(shasum -a 256 "$WORK/$name" | awk '{print $1}')"
            if [[ "$actual" != "$expected" ]]; then
                print -u2 "$name differs: generated $actual, committed $expected"
                exit 1
            fi
        done
        print "Presentation fidelity fixtures reproduce exactly."
        ;;
    --write)
        mkdir -p "$TARGET"
        for name in "${FIXTURES[@]}"; do
            cp "$WORK/$name" "$TARGET/$name"
        done
        print "Presentation fidelity fixtures written to $TARGET"
        ;;
    *)
        print -u2 "usage: ${0:t} [--verify|--reproduce|--write] [fixture-directory]"
        exit 64
        ;;
esac

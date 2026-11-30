#!/bin/zsh
# Runs the real ArgyllCMS 3.5.0 tools on a simulated display to prove that a
# profile built the LumaProfile way carries no vcgt (video-card curve) and
# still describes the display correctly. Needs the pinned archive fetched.
set -euo pipefail

project_root="${0:A:h:h:h}"
archive="$project_root/ThirdParty/ArgyllCMS/Artifacts/Argyll_V3.5.0_macOS11_arm64_bin.tgz"
work="$(mktemp -d)"
/usr/bin/swiftc -O -o "$work/pipeline" \
  "$project_root/Sources/LumaCore/ICCProfileEditor.swift" \
  "$project_root/Sources/LumaCore/VideoSignalFreeProfile.swift" \
  "$project_root/Scripts/ci/profile-pipeline/main.swift"
LUMA_BUILD_HELPER=("$work/pipeline" build)
LUMA_MIGRATE_HELPER=("$work/pipeline" migrate)
/usr/bin/tar -xzf "$archive" -C "$work"
bin="$work/Argyll_V3.5.0/bin"
cd "$work"
cp "/System/Library/ColorSync/Profiles/sRGB Profile.icc" ref.icc

# A calibration like a real dispcal one: white trimmed to 0.968/0.963/0.936
# and a small per-channel gamma change.
/usr/bin/python3 - <<'PY'
rows = []
for i in range(256):
    x = i / 255
    rows.append((x, 0.968 * x ** 1.04, 0.963 * x ** 1.02, 0.936 * x ** 0.97))
def write(name, possible):
    with open(name, "w") as f:
        f.write('CAL    \n\nDESCRIPTOR "Argyll Device Calibration State"\nORIGINATOR "LumaProfile smoke"\n'
                'CREATED "Mon Nov 30 00:00:00 2026"\nKEYWORD "DEVICE_CLASS"\nDEVICE_CLASS "DISPLAY"\n'
                'KEYWORD "COLOR_REP"\nCOLOR_REP "RGB"\n'
                f'KEYWORD "VIDEO_LUT_CALIBRATION_POSSIBLE"\nVIDEO_LUT_CALIBRATION_POSSIBLE "{possible}"\n\n'
                'NUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\nRGB_I RGB_R RGB_G RGB_B \nEND_DATA_FORMAT\n\n'
                'NUMBER_OF_SETS 256\nBEGIN_DATA\n')
        for r in rows:
            f.write("%.7f %.7f %.7f %.7f\n" % r)
        f.write("END_DATA\n")
write("cal.cal", "YES")
PY

has_vcgt() { /usr/bin/python3 -c '
import struct,sys
d=open(sys.argv[1],"rb").read(); n=struct.unpack(">I",d[128:132])[0]
sys.exit(0 if any(d[132+12*i:136+12*i]==b"vcgt" for i in range(n)) else 1)' "$1"; }

# The invariant that matters: a vcgt-free profile must show exactly what the
# old profile + its vcgt showed. The old pipeline drew device value t and the
# vcgt turned it into cal(t); the new pipeline draws cal(t) itself.
/usr/bin/python3 - <<'PY'
import itertools
steps = [i / 7 for i in range(8)]
cal = lambda v: (0.968 * v[0] ** 1.04, 0.963 * v[1] ** 1.02, 0.936 * v[2] ** 0.97)
with open("t-points.txt", "w") as a, open("raw-points.txt", "w") as b:
    for v in itertools.product(steps, steps, steps):
        a.write("%.6f %.6f %.6f\n" % v)
        b.write("%.6f %.6f %.6f\n" % cal(v))
PY
values() { /usr/bin/awk -F'->' 'NF > 1 { n = split($NF, v, " "); print v[1], v[2], v[3] }'; }
# Prints "forward-avg forward-max backward-max": colour difference (dE76) for
# the same light on screen, and device-value difference when ColorSync goes
# from a colour to the screen.
equivalence() {
  "$bin/xicclu" -ff -ia -pl "$1" < t-points.txt | values > old-lab.txt
  "$bin/xicclu" -ff -ia -pl "$2" < raw-points.txt | values > new-lab.txt
  "$bin/xicclu" -fb -ia -pl "$1" < old-lab.txt 2>/dev/null | values > old-dev.txt
  "$bin/xicclu" -fb -ia -pl "$2" < old-lab.txt 2>/dev/null | values > new-dev.txt
  /usr/bin/python3 - <<'PY'
rows = lambda name: [list(map(float, l.split())) for l in open(name)]
o, n = rows("old-lab.txt"), rows("new-lab.txt")
de = [sum((x - y) ** 2 for x, y in zip(p, q)) ** 0.5 for p, q in zip(o, n)]
od, nd = rows("old-dev.txt"), rows("new-dev.txt")
cal = lambda v: (0.968 * max(v[0], 0) ** 1.04, 0.963 * max(v[1], 0) ** 1.02, 0.936 * max(v[2], 0) ** 0.97)
dd = [max(abs(x - y) for x, y in zip(cal(p), q)) for p, q in zip(od, nd)]
assert len(de) == 512 and len(dd) == 512, (len(de), len(dd))
print("%.3f %.3f %.4f" % (sum(de) / len(de), max(de), max(dd)))
PY
}
check() {  # label old new
  read fwd_avg fwd_max back_max <<< "$(equivalence "$2" "$3")"
  echo "$1: same screen light dE avg $fwd_avg max $fwd_max; colour-to-screen device difference max $back_max"
  if (( fwd_avg > 0.2 || fwd_max > 1.0 || back_max > 0.005 )); then
    echo "FAIL: $1 does not match the old profile + vcgt"; failures=$((failures+1))
  fi
}

# Measured through the calibration, as dispread -K does.
"$bin/targen" -d3 -e4 -B4 -s9 -g21 -f220 t >/dev/null
"$bin/fakeread" -k cal.cal ref.icc t >/dev/null
failures=0
for model in -as -am -aX; do
  echo "== model $model"
  # Old way (control): calibration lands in a vcgt tag.
  "$bin/colprof" -qh $model -Y "c:$work/cal.cal" -O old.icc t >/dev/null
  if has_vcgt old.icc; then echo "control: old profile has vcgt (expected)"; else echo "control FAILED: old profile has no vcgt"; failures=$((failures+1)); fi

  # LumaProfile's builder, run for real: no-VideoLUT copy of the cal, then applycal.
  "${LUMA_BUILD_HELPER[@]}" "$bin" "$work/cal.cal" "$work/t.ti3" "$work/new$model.icc" "$model"
  if has_vcgt "new$model.icc"; then echo "FAIL: new profile has a vcgt tag"; failures=$((failures+1)); else echo "ok: new profile has no vcgt tag"; fi
  check "new profile ($model)" old.icc "new$model.icc"
  # Accuracy Check measures through the calibration and compares against the
  # profile with it removed again (applycal -u): that must be the old profile.
  "$bin/applycal" -u "new$model.icc" "back$model.icc" >/dev/null
  "$bin/xicclu" -ff -ia -pl old.icc < t-points.txt | values > a.txt
  "$bin/xicclu" -ff -ia -pl "back$model.icc" < t-points.txt | values > b.txt
  back_de="$(/usr/bin/paste -d' ' a.txt b.txt | /usr/bin/awk '{ d = sqrt(($1-$4)^2 + ($2-$5)^2 + ($3-$6)^2); if (d > m) m = d } END { printf "%.4f", m + 0 }')"
  echo "accuracy-check profile (applycal -u): max dE to old profile $back_de"
  if (( back_de > 0.05 )); then echo "FAIL: applycal -u does not give back the measured profile"; failures=$((failures+1)); fi
done

# Earlier profiles: LumaProfile rebuilds the cal from the vcgt and strips it.
"$bin/colprof" -qh -as -Y "c:$work/cal.cal" -O earlier.icc t >/dev/null
"${LUMA_MIGRATE_HELPER[@]}" "$bin" "$work/earlier.icc" "$work/migrated.icc"
if has_vcgt migrated.icc; then echo "FAIL: migrated profile still has vcgt"; failures=$((failures+1)); else echo "ok: migrated profile has no vcgt tag"; fi
check "converted earlier profile" earlier.icc migrated.icc

echo "failures: $failures"
exit $failures

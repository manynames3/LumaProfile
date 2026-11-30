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

avg_de() { "$bin/profcheck" -k "$1" "$2" | /usr/bin/sed -n 's/.*avg\. = \([0-9.]*\),.*/\1/p'; }

# Measured through the calibration, as dispread -K does.
"$bin/targen" -d3 -e4 -B4 -s9 -g21 -f220 t >/dev/null
"$bin/fakeread" -k cal.cal ref.icc t >/dev/null
# Independent raw-device check set: what the panel does with no calibration.
"$bin/targen" -d3 -e4 -B4 -s5 -g17 -f96 -q c >/dev/null
"$bin/fakeread" ref.icc c >/dev/null

failures=0
for model in -as -am -aX; do
  echo "== model $model"
  # Old way (control): calibration lands in a vcgt tag.
  "$bin/colprof" -qh $model -Y "c:$work/cal.cal" -O old.icc t >/dev/null
  if has_vcgt old.icc; then echo "control: old profile has vcgt (expected)"; else echo "control FAILED: old profile has no vcgt"; failures=$((failures+1)); fi

  # LumaProfile's builder, run for real: no-VideoLUT copy of the cal, then applycal.
  "${LUMA_BUILD_HELPER[@]}" "$bin" "$work/cal.cal" "$work/t.ti3" "$work/new$model.icc" "$model"
  if has_vcgt "new$model.icc"; then echo "FAIL: new profile has a vcgt tag"; failures=$((failures+1)); else echo "ok: new profile has no vcgt tag"; fi
  new_de="$(avg_de c.ti3 "new$model.icc")"
  old_de_raw="$(avg_de c.ti3 old.icc)"
  echo "raw panel vs new profile: average dE $new_de (old profile without its vcgt would be $old_de_raw)"
  if (( new_de > 1.0 )); then echo "FAIL: new profile does not describe the raw panel"; failures=$((failures+1)); fi
done

# Earlier profiles: LumaProfile rebuilds the cal from the vcgt and strips it.
"$bin/colprof" -qh -as -Y "c:$work/cal.cal" -O earlier.icc t >/dev/null
"${LUMA_MIGRATE_HELPER[@]}" "$bin" "$work/earlier.icc" "$work/migrated.icc"
if has_vcgt migrated.icc; then echo "FAIL: migrated profile still has vcgt"; failures=$((failures+1)); else echo "ok: migrated profile has no vcgt tag"; fi
mig_de="$(avg_de c.ti3 migrated.icc)"
echo "raw panel vs migrated profile: average dE $mig_de"
if (( mig_de > 1.0 )); then echo "FAIL: migrated profile does not describe the raw panel"; failures=$((failures+1)); fi

echo "failures: $failures"
exit $failures

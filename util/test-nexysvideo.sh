#!/usr/bin/env bash
# Copyright Mark Hayter.
# Licensed under the Apache License, Version 2.0, see LICENSE for details.
# SPDX-License-Identifier: Apache-2.0
#
# Build a top's Nexys Video bitstream and run its board tests; see usage below.
# The board's setup is in README.md. The bitstream takes 15 minutes or more, the tests 2.
# Afterwards the board runs oled_demo.
set -uo pipefail

usage() {
  cat <<'EOF'
Usage: util/test-nexysvideo.sh [-d] [-m] [-l dir] wren|cactuswren|giantwren
  -d      with usb_ehci, which has one port: a flash drive is directly on it, and not a hub with a
          drive and a keyboard, so run the enumeration test in place of the hub and keyboard ones
  -m      afterwards, measure: CoreMark, perf_test, usbdev_stream_test three times,
          and how fast the USB host reads a flash drive
  -l dir  where the logs go (default build/nexysvideo-<top>)
Vivado must be on the PATH, and the top regenerated (util/regen.sh).
Exit status: 0 if every test passes.
EOF
}

measure=0
direct=0
logs=
while getopts "dml:h" opt; do
  case $opt in
    d) direct=1 ;;
    m) measure=1 ;;
    l) logs=$OPTARG ;;
    h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done
shift $((OPTIND - 1))
[ $# = 1 ] || { usage >&2; exit 2; }
top=$1

D=@pavona_pavona//sw/device
S=_fpga_nexysvideo_test_rom
usbdev=$D/tests:usbdev
smoke=(aon_timer clkmgr gpio pwm pwrmgr rstmgr rv_plic rv_timer spi_device_flash sram_ctrl uart)
case $top in
  wren) config=() ;;
  cactuswren) config=(--config=kudu) ;;
  giantwren) config=(--config=vexii) ;;
  *) usage >&2; exit 2 ;;
esac
# The top's USB host, from what util/regen.sh wrote (USB_HOST in util/wren_boards.py).
usb_host=$(grep -oEm1 'usb_(ehci|ohci)$' "hw/top_$top/top_$top.core") || {
  echo "hw/top_$top has no USB host: run util/regen.sh first" >&2
  exit 2
}
case $usb_host,$direct in
  usb_ohci,0) host_tests=(tinyusb_{enum,hid,hub,msc,two_port}_test) ;;
  usb_ehci,0) host_tests=(tinyusb_{hid,hub,init,msc}_test) ;;
  usb_ehci,1) host_tests=(tinyusb_{enum,init,msc}_test) ;;
  *) echo "-d is for usb_ehci, and hw/top_$top has $usb_host" >&2; exit 2 ;;
esac
# By itself and first: the OLED then shows which top is being tested, until the next test starts.
first=//hw/wren/sw/tests:oled_test$S
tests=("$D/examples/hello_world:hello_world$S" "$D/lib/base:crc32_functest$S")
for t in "${smoke[@]}"; do tests+=("$D/tests:${t}_smoketest$S"); done
for t in napot tor; do tests+=("$D/tests:pmp_smoketest_$t$S"); done
for t in baud_rate loopback parity_break tx_rx; do tests+=("$D/tests:uart_${t}_test$S"); done
for t in csr_test smoketest "${host_tests[@]}"; do
  tests+=("//hw/wren/sw/tests:${usb_host}_$t$S")
done
for t in aon_pullup aon_wake_reset config_host iso mem mixed pincfg pullup setuprx stream \
  toggle_restore vbus; do
  tests+=("${usbdev}_${t}_test$S")
done
tests+=("//hw/wren/sw/tests:crash_dump_test$S" "//hw/wren/sw/tests:normal_sleep_test$S"
  "//hw/wren/sw/tests:rv_dm_debug_test$S")
# By itself and last: the host's USB port has stopped answering after it.
last=${usbdev}_test$S
# Left running at the end, not counted as a test: it turns the OLED off after 10 minutes.
demo=//hw/wren/sw/tests:oled_demo$S

cd "$(dirname "$0")/.." || exit 1
logs=${logs:-build/nexysvideo-$top}
mkdir -p "$logs" && logs=$(cd "$logs" && pwd) || exit 1
bazel=../pavona/.bin/bazelisk
results() { grep -ahE '(PASSED|FAILED|TIMEOUT) in|NO STATUS|FAILED TO BUILD' "$@" | tr -s ' '; }

echo "$top at $(git describe --always --dirty): building"
"$bazel" build "${config[@]}" "$first" "${tests[@]}" "$last" "$demo" > "$logs/build.log" 2>&1 || {
  echo "Build failed: $logs/build.log"
  grep -aE '^ERROR|Timing failed' "$logs/build.log" | head -5
  exit 1
}
# shellcheck disable=SC2012  # the newest: Bazel has one for each configuration
timing=$(ls -t bazel-out/*/bin/"hw/top_$top"/bitstream/build.fpga_nexysvideo/*/synth-vivado/*.runs/impl_1/*timing_summary_*route*.rpt \
  2> /dev/null | head -1)
[ -z "$timing" ] || awk '/Design Timing Summary/ {f = 1}
  f && $1 ~ /^-?[0-9]+\.[0-9]+$/ {print "slack " $1 " ns, hold " $5 " ns"; exit}' "$timing"

run() {  # log, Bazel options and tests
  local log=$1
  shift
  "$bazel" test "${config[@]}" --keep_going --nocache_test_results "$@" > "$log" 2>&1
}
run "$logs/first.log" --test_timeout=60 "$first"
run "$logs/tests.log" --test_timeout=120 "${tests[@]}"
run "$logs/last.log" --test_timeout=60 "$last"
bad=$(results "$logs"/{first,tests,last}.log | grep -v PASSED)
echo "$(results "$logs"/{first,tests,last}.log | grep -c PASSED) of $((${#tests[@]} + 2)) tests pass"
if [ -n "$bad" ]; then
  echo "$bad"
  # A repeat of the test overwrites Bazel's copy.
  grep -ahoE '\(see [^)]*test\.log\)' "$logs"/{first,tests,last}.log | sort -u | tr -d '()' |
    while read -r _ log; do cp "$log" "$logs/failed-$(basename "$(dirname "$log")").log"; done
  echo "Logs: $logs/failed-*.log"
fi

if [ $measure = 1 ]; then
  # Pavona's -Oz comes after any --copt, and it limits inlining; so switch that off and give the
  # compiler proper its option.
  run "$logs/measure.log" --test_timeout=120 --test_output=all --features=-minsize \
    "--per_file_copt=.*(coremark|perf_test).*@-Xclang,-O3" \
    "//hw/wren/sw/tests:perf_test$S" "@pavona_pavona//third_party/coremark/top_egret:coremark_test$S" ||
    bad+=" measurement"
  tr -d '\r' < "$logs/measure.log" | grep -aoE '(CLOCK|BENCH) .*=.*|Correct operation validated'
  tr -d '\r' < "$logs/measure.log" | awk '
    /CLOCK core=/ {sub(/.*built for /, ""); khz = $1}
    /Total ticks/ {ticks = $NF}
    /Iterations  / {n = $NF}
    END {if (khz && ticks) printf "CoreMark %.1f (%.2f per MHz)\n", n * khz * 1e3 / ticks, n * 1e6 / ticks}'
  for i in 1 2 3; do
    run "$logs/stream$i.log" --test_timeout=60 "${usbdev}_stream_test$S" || bad+=" stream"
    results "$logs/stream$i.log" | sed 's/.*:/USB streaming: /'
  done
  run "$logs/msc-speed.log" --test_timeout=120 --test_output=all \
    "//hw/wren/sw/tests:${usb_host}_tinyusb_msc_speed_test$S" || bad+=" msc-speed"
  tr -d '\r' < "$logs/msc-speed.log" | grep -aoE '(THRESHOLD|DRIVE|SPEED) .*'
fi
run "$logs/demo.log" --test_timeout=60 "$demo" || {
  bad+=" demo"
  echo "oled_demo failed: $logs/demo.log"
}
[ -z "$bad" ]

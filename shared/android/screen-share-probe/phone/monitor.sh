#!/system/bin/sh
# Probe only (docs/research/android-screen-share-probe.md): the phone's cost while sharing. Every INTERVAL seconds: the battery and HAL
# temperatures, the thermal status, and top's CPU per process over that interval (all processes of the
# kernel, so the Linux side's gateway, pasta and relay show up too; 800% = all 8 cores).
#   adb shell sh /data/local/tmp/rungic-probe/monitor.sh SECONDS [INTERVAL] > mon.txt
seconds=$1
interval=${2:-5}
i=0
while [ $((i * interval)) -lt "$seconds" ]; do
  echo "=== $(date +%s)"
  dumpsys battery | grep -E '^  temperature:'
  dumpsys thermalservice | grep -m1 'Thermal Status'
  dumpsys thermalservice | sed -n '/^Current temperatures from HAL/,/^Current cooling/p' \
    | grep -E 'mName=(CPU[0-9]|GPU[01]|skin|battery),'
  top -b -d "$interval" -n 2 -m 25 -o PID,USER,%CPU,RES,CMDLINE -s 3 | awk '/^Tasks/{f++} f==2'
  i=$((i + 1))
done

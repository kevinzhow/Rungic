#!/system/bin/sh
# Probe only (docs/research/android-screen-share-probe.md): one scrcpy-server 5.1 session (it serves one viewer, then exits), in the
# background, listening on @scrcpy_1a2b3c4d for the relays. Extra key=value options override.
# cleanup=false: cleanup deletes the jar (and only it would apply stay_awake); the clock activity keeps
# the screen on.
#   adb shell sh /data/local/tmp/rungic-probe/serve.sh [max_fps=60 ...]
cd /data/local/tmp/rungic-probe || exit 1
CLASSPATH=scrcpy-server.jar setsid nohup app_process / com.genymobile.scrcpy.Server 5.1 \
  scid=1a2b3c4d log_level=info tunnel_forward=true audio=false control=true video_codec=h264 \
  max_size=1920 max_fps=60 video_bit_rate=8000000 send_dummy_byte=false send_device_meta=false \
  cleanup=false "$@" > server.log 2>&1 < /dev/null &
echo "server pid $!"

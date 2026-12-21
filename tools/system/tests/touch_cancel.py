# SPDX-License-Identifier: MIT
"""A touch point left down in KWin keeps every click away from the windows; rungic-workspace-input's
touch-cancel ends it without tapping anything (Rungic Link's remote desktop, G100 2026-12-21: the
viewer's clicks did nothing until one real tap on the phone; rungic-remote release-touch now runs it
before each session). On a phone-sized headless KWin with two windows: a finger rests on one (a
fake-input client that never lifts it), and a click on the other's button does nothing, as KWin moves
no pointer focus during a touch. After touch-cancel the finger's window has had its touch cancelled,
neither window got a touch, a press or a click from it, and the same click presses the button."""
import os
import subprocess
import time
from pathlib import Path

import harness

HELPER = os.environ.get('RUNGIC_WORKSPACE_INPUT', '/usr/libexec/rungic-workspace-input')
PROTOCOL = Path('/usr/share/plasma-wayland-protocols/fake-input.xml')
# Logs, ahead of GTK, the touch and button events the window gets, and its button's clicks.
APP = '''
import sys, gi
gi.require_version("Gtk", "3.0"); gi.require_version("Gdk", "3.0")
from gi.repository import Gtk, Gdk
title, log = sys.argv[1], sys.argv[2]
def note(text):
    with open(log, "a") as f:
        f.write(text + "\\n")
names = {Gdk.EventType.TOUCH_BEGIN: "touch-begin", Gdk.EventType.TOUCH_END: "touch-end",
         Gdk.EventType.TOUCH_CANCEL: "touch-cancel", Gdk.EventType.BUTTON_PRESS: "press"}
def handler(event, *data):
    if event.get_event_type() in names:
        note(names[event.get_event_type()])
    Gtk.main_do_event(event)
Gdk.event_handler_set(handler)
w = Gtk.Window(title=title)
w.set_default_size(500, 400)
w.add_events(Gdk.EventMask.TOUCH_MASK | Gdk.EventMask.BUTTON_PRESS_MASK)
button = Gtk.Button(label="press")
button.connect("clicked", lambda *a: note("clicked"))
w.add(button)
w.connect("destroy", Gtk.main_quit)
w.show_all()
Gtk.main()
'''
# The two windows apart: the finger's in the upper half, the clicked one in the lower.
PLACE = '''
const wins = workspace.stackingOrder;
for (let i = 0; i < wins.length; i++) {
  const w = wins[i], f = w.frameGeometry;
  if (w.caption == "finger app") w.frameGeometry = {x: 100, y: 300, width: f.width, height: f.height};
  if (w.caption == "click app") w.frameGeometry = {x: 100, y: 1500, width: f.width, height: f.height};
}
callDBus("SERVICE", "/com/rungic/Cua", "com.rungic.Cua", "Report", "{}");
'''
# A finger that stays down: fake-input touch_down, then nothing until its stdin closes.
FINGER = r'''
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wayland-client.h>
#include "fake-input-client-protocol.h"
static struct org_kde_kwin_fake_input *input;
static void global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version) {
    if (strcmp(interface, "org_kde_kwin_fake_input") == 0)
        input = wl_registry_bind(registry, name, &org_kde_kwin_fake_input_interface, version < 4 ? version : 4);
}
static void global_remove(void *data, struct wl_registry *registry, uint32_t name) {}
static const struct wl_registry_listener listener = {global, global_remove};
int main(int argc, char **argv) {
    struct wl_display *display = wl_display_connect(NULL);
    if (!display) return 1;
    wl_registry_add_listener(wl_display_get_registry(display), &listener, NULL);
    wl_display_roundtrip(display);
    if (!input) return 2;
    org_kde_kwin_fake_input_authenticate(input, "system test", "a finger left down");
    org_kde_kwin_fake_input_touch_down(input, 0, wl_fixed_from_double(atof(argv[1])), wl_fixed_from_double(atof(argv[2])));
    org_kde_kwin_fake_input_touch_frame(input);
    wl_display_roundtrip(display);
    puts("down");
    fflush(stdout);
    char line[16];
    while (fgets(line, sizeof line, stdin)) {}
    return 0;
}
'''


def build_finger(tmp):
    for kind, out in (('client-header', 'fake-input-client-protocol.h'), ('private-code', 'fake-input-protocol.c')):
        subprocess.run(['wayland-scanner', kind, str(PROTOCOL), str(tmp / out)], check=True)
    (tmp / 'finger.c').write_text(FINGER)
    flags = subprocess.run(['pkg-config', '--cflags', '--libs', 'wayland-client'], check=True, capture_output=True,
                           text=True).stdout.split()
    subprocess.run(['cc', '-o', str(tmp / 'finger'), '-I', str(tmp), str(tmp / 'finger.c'), str(tmp / 'fake-input-protocol.c'),
                    *flags], check=True)
    return tmp / 'finger'


def centre(frame):
    x, y, width, height = frame
    return x + width / 2, y + height / 2


def inside(point, frame):
    x, y, width, height = frame
    return x <= point[0] < x + width and y <= point[1] < y + height


def lines(path):
    return path.read_text().split() if path.exists() else []


# covers[system]: desktop.rungic-link/E6
def test():
    tmp = Path(os.environ.get('TOUCH_CANCEL_TMP', '/tmp/touch-cancel'))
    tmp.mkdir(parents=True, exist_ok=True)
    finger_bin = build_finger(tmp)
    (tmp / 'app.py').write_text(APP)
    held, clicked = tmp / 'held.log', tmp / 'clicked.log'
    for log in (held, clicked):
        log.unlink(missing_ok=True)
    with harness.Session(1080, 2400) as s:
        s.start(['python3', str(tmp / 'app.py'), 'finger app', str(held)])
        first = s.wait_for(lambda: s.find(caption='finger app'), 20, 'the finger app')
        s.start(['python3', str(tmp / 'app.py'), 'click app', str(clicked)])
        s.wait_for(lambda: s.find(caption='click app'), 20, 'the click app')
        s.kwin_api._script(PLACE)
        first = s.wait_for(lambda: s.find(caption='finger app', frame=[100, 300, *s.find(caption='finger app')['frame'][2:]]),
                           10, 'the finger app moved up')
        target = s.wait_for(lambda: s.find(caption='click app', frame=[100, 1500, *s.find(caption='click app')['frame'][2:]]),
                            10, 'the click app moved down')
        target_at, finger_at = centre(target['frame']), centre(first['frame'])
        s.check(not inside(target_at, first['frame']) and not inside(finger_at, target['frame']),
                'the two windows do not cover each other\'s middle')
        # The pointer starts where no window is: during the touch KWin would keep it there.
        empty = next(p for p in ((5, 2395), (1075, 2395), (5, 5), (1075, 5))
                     if not any(inside(p, w['frame']) for w in s.stack()))
        s.pointer().glide(*empty)
        time.sleep(0.3)

        finger = subprocess.Popen([str(finger_bin), str(finger_at[0]), str(finger_at[1])], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, text=True)
        s.children.append(finger)
        s.check(finger.stdout.readline().strip() == 'down', 'a finger is down on the finger app')
        s.wait_for(lambda: 'touch-begin' in lines(held), 10, 'the finger app touched')
        s.tap(*target_at)
        time.sleep(0.5)
        s.check('clicked' not in lines(clicked), 'with the finger down, a click on the other app does nothing')

        done = subprocess.run([HELPER], input='touch-cancel\n', capture_output=True, text=True, timeout=10)
        s.check(done.stdout.strip() == 'ok', f'touch-cancel answers ok (got {done.stdout.strip() or done.stderr.strip()!r})')
        s.wait_for(lambda: 'touch-cancel' in lines(held), 10, "the finger's touch cancelled")
        time.sleep(0.5)
        s.check(lines(held).count('touch-begin') == 1 and 'clicked' not in lines(held) and 'touch-end' not in lines(held),
                f'the finger app got no new touch, no release and no click from touch-cancel: {lines(held)}')
        s.check(not ({'touch-begin', 'press', 'clicked'} & set(lines(clicked))),
                f'the click app got no touch, press or click from touch-cancel: {lines(clicked)}')

        s.tap(*target_at)
        s.wait_for(lambda: 'clicked' in lines(clicked), 10, 'the click after touch-cancel')
        s.check(lines(clicked).count('clicked') == 1, 'after touch-cancel the same click presses the button, once')
        finger.stdin.close()
        return s.steps


if __name__ == '__main__':
    harness.run('touch_cancel', test)

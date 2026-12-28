#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""The phone's 连接电脑 page and a paired computer's page (docs/123 §4, “手机上的配对页”): the
Agent app's real QML (SettingsPage, LinkPairPage, LinkComputerPage) on the design system, run
offline (assistant_qml.py). Only the voice service's D-Bus client is a stand-in: the test plays
the service's Link* replies and its `link-pairing` events as rungic_link/pairing_page.py sends them
(its gateway side is tested in kevinzhow/rungic-link's gateway/tests/test_rungic_link.py).

With RL_SHOTS=<folder> and RL_FONTS=<folder with Noto Sans, Noto Sans CJK SC, Noto Sans Mono> it
also renders each state in Simplified Chinese (the app's own catalog), light and dark, at the
phone's 360 × 800 logical pixels and scale 3 (`python3 test_link_pair_page.py shots`). Requires
PySide6 (Babel for the pictures).
"""
import json
import os
import subprocess
import sys
import time
import unittest
from pathlib import Path

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
if len(sys.argv) > 2 and sys.argv[1] == '_shot':
    os.environ['QT_SCALE_FACTOR'] = '3'
sys.path.insert(0, str(HERE))
import assistant_qml as q  # noqa: E402

NOW_MS = int(time.time() * 1000)
COMPUTERS = [
    {'id': 'ab' * 32, 'name': '办公室的 Mac mini', 'platform': 'macos', 'grants': ['sms', 'calls', 'desktop'],
     'pairedAt': NOW_MS - 5 * 86400000, 'lastSeen': NOW_MS - 60000, 'lastPath': 'lan', 'online': True},
    {'id': 'cd' * 32, 'name': 'OPPO Find X8', 'platform': 'android', 'grants': ['sms', 'calls'],
     'pairedAt': NOW_MS - 2 * 86400000, 'lastSeen': NOW_MS - 3 * 86400000, 'lastPath': 'mesh', 'online': False},
]
OPENED = {'name': 'G100', 'shownName': 'G100', 'phoneId': 'ef' * 32, 'port': 47390, 'started': False,
          'addresses': ['192.0.2.86'], 'grants': ['sms', 'calls', 'desktop', 'android'], 'optIn': [],
          'peers': COMPUTERS}
ASK = {'type': 'link-pairing', 'event': 'confirm', 'request': 3, 'name': '家里的 MacBook Air', 'platform': 'macos',
       'computerId': '12' * 32, 'code': '482913', 'grants': ['sms', 'calls', 'desktop', 'android']}


def ended(kind, request=3, **more):
    return {'type': 'link-pairing', 'event': kind, 'request': request, 'name': ASK['name'], 'computerId': ASK['computerId'], **more}


class Page:
    """The app with 连接电脑 open (or the settings page), the service played by the test."""

    def __init__(self, stage, engine, first='LinkPairPage.qml'):
        self.stage, self.engine = stage, engine
        self.root = stage.load(engine, 'Main')
        self.content = q.content(self.root)
        q.spin(0.2)
        q.js(engine, self.root, f'openSettings("{first}")')
        q.spin(0.6)

    def page(self, name='LinkPairPage'):
        found = q.of_type(self.content, name)
        return found[-1] if found else None

    def requests(self, method=None):
        return [c[1:] for c in q.calls(self.engine) if c[0] == 'request' and (method is None or c[1] == method)]

    def reply(self, method, value):
        q.send(self.engine, 'replied', method, value)
        q.spin(0.15)

    def event(self, value):
        q.send(self.engine, 'event', value)
        q.spin(0.15)

    def texts(self):
        return q.texts(self.content)

    def button(self, text):
        for item in q.items(self.content):
            if item.property('text') == text and q.shown(item) and item.metaObject().indexOfSignal('clicked()') >= 0:
                return item
        raise AssertionError(f'no button {text!r} in {self.texts()}')

    def tap(self, item):
        """A finger's tap on the item (a switch row flips as it does on the phone)."""
        from PySide6.QtCore import QPointF, Qt
        from PySide6.QtTest import QTest
        point = item.mapToScene(QPointF(item.width() / 2, item.height() / 2)).toPoint()
        QTest.mouseClick(self.root, Qt.LeftButton, Qt.NoModifier, point)
        q.spin(0.15)

    def toggles(self):
        return {t.property('text'): t for t in q.of_type(self.content, 'ToggleRow') if q.shown(t)}


class LinkPairPageTest(unittest.TestCase):
    def setUp(self):
        self.stage = q.Stage()
        self.engine = self.stage.engine()

    def tearDown(self):
        self.engine.deleteLater()
        q.spin(0.05)
        self.stage.close()

    def open(self, first='LinkPairPage.qml', opened=OPENED):
        app = Page(self.stage, self.engine, first)
        if first == 'LinkPairPage.qml' and opened is not None:
            self.assertEqual(app.requests('LinkOpen'), [['LinkOpen']], 'opening the page turns pairing mode on')
            app.reply('LinkOpen', opened)
        return app

    # covers: desktop.rungic-link/E11
    def test_settings_has_the_row_and_counts_the_paired_computers(self):
        app = self.open('SettingsPage.qml')
        self.assertIn(['LinkPeers'], app.requests(), 'the count comes without starting Rungic Link')
        app.reply('LinkPeers', {'running': False, 'peers': COMPUTERS})
        self.assertIn('Connect a computer', app.texts())
        self.assertIn('2 computers', app.texts())
        q.click(app.button('Connect a computer'))
        q.spin(0.6)
        self.assertIsNotNone(app.page(), 'the row opens 连接电脑')
        self.assertEqual(app.requests('LinkOpen'), [['LinkOpen']])

    # covers: desktop.rungic-link/E11
    def test_waiting_shows_the_phone_how_to_start_and_the_paired_computers(self):
        app = self.open(opened={**OPENED, 'started': True})
        texts = app.texts()
        self.assertIn('Waiting for a computer', texts)
        self.assertTrue([t for t in texts if '“G100” under Connect phone' in t])
        self.assertIn('192.0.2.86', texts)
        self.assertTrue([t for t in texts if t.startswith('Rungic Link was off')], 'it says Rungic Link was turned on')
        self.assertIn('办公室的 Mac mini', texts)
        self.assertIn('Online · Text messages, Calls, Remote desktop', texts)
        self.assertTrue([t for t in texts if t.startswith('Last connected') and t.endswith('· Text messages, Calls')])
        self.assertFalse([b for b in ('Match', "Don't match") if b in texts], 'nothing to answer yet')

    # covers: desktop.rungic-link/E11
    def test_a_request_shows_the_digits_and_grants_and_match_sends_the_ticked_ones(self):
        app = self.open()
        app.event(ASK)
        page = app.page()
        self.assertEqual(page.property('stage'), 'request')
        texts = app.texts()
        self.assertIn('家里的 MacBook Air wants to connect to this phone', texts)
        self.assertIn('482 913', texts)
        toggles = app.toggles()
        self.assertEqual({k: t.property('checked') for k, t in toggles.items()},
                         {'Text messages': True, 'Calls': True, 'Remote desktop': True, 'Android screen and control': True},
                         'everything is ticked by default (2026-12-29)')
        app.tap(toggles['Calls'])                       # the person unticks calls
        q.click(app.button('Match'))
        [answer] = app.requests('LinkAnswer')
        self.assertEqual(json.loads(answer[1][0]), {'request': 3, 'accept': True, 'grants': ['sms', 'desktop', 'android']})
        self.assertEqual(page.property('stage'), 'confirmed')
        self.assertIn('Waiting for the computer', app.texts())
        app.event(ended('paired'))
        self.assertEqual(page.property('stage'), 'paired')
        self.assertIn('Connected to 家里的 MacBook Air', app.texts())
        self.assertTrue([t for t in app.texts() if 'may now use: Text messages, Remote desktop, Android screen and control.' in t])
        self.assertIn(['LinkPeers'], app.requests(), 'the list is read again with the new computer')
        q.click(app.button('Done'))
        q.spin(0.6)
        self.assertIn(['LinkClose'], app.requests(), 'done leaves the page, and pairing mode ends')

    # covers: desktop.rungic-link/E12
    def test_the_phones_own_helper_registers_with_nothing_to_allow(self):
        app = self.open()
        app.event(dict(ASK, name='Rungic 助手', platform='android', grants=[]))
        self.assertIn('482 913', app.texts())
        self.assertEqual(app.toggles(), {})
        self.assertNotIn('Allow this computer', app.texts())
        q.click(app.button('Match'))
        sent = json.loads(app.requests('LinkAnswer')[-1][1][0])
        self.assertEqual(sent, {'request': 3, 'accept': True, 'grants': []})
        app.event(ended('paired', name='Rungic 助手'))
        self.assertFalse([t for t in app.texts() if 'may now use' in t], 'no empty list of what it may use')

    # covers: desktop.rungic-link/E11
    def test_dont_match_and_the_other_ways_a_request_ends(self):
        app = self.open()
        page = app.page()
        app.event(ASK)
        q.click(app.button("Don't match"))
        [answer] = app.requests('LinkAnswer')
        self.assertEqual(json.loads(answer[1][0])['accept'], False)
        app.event(ended('failed', reason='rejected'))
        self.assertEqual(page.property('stage'), 'mismatch')
        self.assertTrue([t for t in app.texts() if t.startswith("The digits didn't match")])
        q.click(app.button('OK'))
        self.assertEqual(page.property('stage'), 'waiting')
        for reason, stage, words in (('timeout', 'timeout', 'Nobody confirmed within 2 minutes'),
                                     ('left', 'left', 'cancelled or went away')):
            app.event(ASK)
            app.event(ended('failed', reason=reason))
            self.assertEqual(page.property('stage'), stage)
            self.assertTrue([t for t in app.texts() if words in t], words)
            q.click(app.button('OK'))
        # Another request's end is not this one's; a superseded attempt waits for its newer one.
        app.event(ASK)
        app.event(ended('failed', request=2, reason='timeout'))
        self.assertEqual(page.property('stage'), 'request')
        app.event(ended('failed', reason='superseded'))
        self.assertEqual(page.property('stage'), 'waiting')
        app.event({**ASK, 'request': 4, 'code': '063859'})
        self.assertIn('063 859', app.texts())
        app.event(ended('gone', request=4))
        self.assertEqual(page.property('stage'), 'left')

    # covers: desktop.rungic-link/E11
    def test_someone_else_pairing_or_a_gateway_that_stops_is_said_and_can_be_retried(self):
        app = self.open(opened={'error': {'code': 'busy', 'message': 'another pairing prompt is open'}})
        self.assertIn('Another pairing is open', app.texts())
        self.assertTrue([t for t in app.texts() if 'rungic-link pair in a terminal' in t])
        q.click(app.button('Try again'))
        self.assertEqual(len(app.requests('LinkOpen')), 2)
        app.reply('LinkOpen', OPENED)
        self.assertIn('Waiting for a computer', app.texts())
        app.event({'type': 'link-pairing', 'event': 'closed'})
        self.assertIn('Rungic Link stopped', app.texts())
        app2 = app
        app2.reply('LinkOpen', {'error': {'code': 'not_started', 'message': 'Failed to enable unit'}})
        self.assertIn("Rungic Link didn't start", app.texts())
        self.assertIn('Failed to enable unit', app.texts())

    # covers: desktop.rungic-link/E11
    def test_leaving_the_page_ends_pairing_mode_and_a_computer_page_pauses_it(self):
        app = self.open()
        row = app.button('OPPO Find X8')
        q.click(row)
        q.spin(0.8)
        self.assertIsNotNone(app.page('LinkComputerPage'))
        self.assertEqual(app.requests('LinkClose'), [['LinkClose']], 'a page over it is leaving it')
        q.js(self.engine, app.root, 'back()')
        q.spin(0.8)
        self.assertEqual(len(app.requests('LinkOpen')), 2, 'back on it, computers may pair again')
        app.reply('LinkOpen', OPENED)
        q.js(self.engine, app.root, 'back()')
        q.spin(0.8)
        self.assertEqual(len(app.requests('LinkClose')), 2)

    # covers: desktop.rungic-link/E11
    def test_a_computer_page_changes_grants_and_removes_the_computer(self):
        app = self.open()
        q.click(app.button('OPPO Find X8'))
        q.spin(0.8)
        texts = app.texts()
        self.assertIn('OPPO Find X8', texts)
        self.assertTrue([t for t in texts if t.startswith('Last connected')])
        toggles = app.toggles()
        self.assertEqual({k for k, t in toggles.items() if t.property('checked')}, {'Text messages', 'Calls'})
        app.tap(toggles['Remote desktop'])
        [grant] = app.requests('LinkGrant')
        self.assertEqual(json.loads(grant[1][0]), {'peer': 'cd' * 32, 'grant': 'desktop', 'allow': True})
        app.reply('LinkGrant', {'peer': {'id': 'cd' * 32, 'name': 'OPPO Find X8', 'grants': ['sms', 'calls', 'desktop']}})
        self.assertTrue(app.toggles()['Remote desktop'].property('checked'))
        app.tap(app.toggles()['Calls'])
        app.reply('LinkGrant', {'error': {'code': 'not_found', 'message': 'no paired computer with that id'}})
        self.assertIn('no paired computer with that id', app.texts())
        self.assertTrue(app.toggles()['Calls'].property('checked'), 'a refused change shows what is allowed')
        # 移除 asks first; 取消 goes back to the page and nothing is forgotten.
        q.click(app.button('Remove this computer'))
        self.assertEqual(app.requests('LinkForget'), [], 'removing asks first')
        self.assertIn('Remove this computer?', app.texts())
        self.assertTrue([t for t in app.texts() if t.startswith('OPPO Find X8 can no longer reach this phone')])
        self.assertEqual(app.toggles(), {}, 'the question alone, without the switches')
        q.click(app.button('Cancel'))
        self.assertEqual(app.requests('LinkForget'), [])
        self.assertNotIn('Remove this computer?', app.texts())
        self.assertIn('Remote desktop', app.toggles())
        q.click(app.button('Remove this computer'))
        q.click(app.button('Remove'))
        self.assertEqual(app.requests('LinkForget'), [['LinkForget', ['cd' * 32]]])
        app.reply('LinkForget', {'forgot': {'id': 'cd' * 32, 'name': 'OPPO Find X8'}})
        q.spin(0.8)
        self.assertIsNone(app.page('LinkComputerPage'), 'removed: back on 连接电脑')


# ---- pictures --------------------------------------------------------------------------------------
SHOTS = ['settings', 'waiting', 'request', 'confirmed', 'paired', 'mismatch', 'timeout', 'left', 'busy', 'computer', 'remove']


def shot(out, screen, look, fonts):
    """One picture, in a process of its own (QT_SCALE_FACTOR is read once)."""
    from babel.messages.pofile import read_po
    from PySide6.QtGui import QFont, QFontDatabase
    from PySide6.QtQuick import QQuickWindow  # noqa: F401  (the root object as a QQuickWindow: grabWindow)
    for f in sorted(Path(fonts).iterdir()):
        QFontDatabase.addApplicationFont(str(f))
    QFont.insertSubstitution('Noto Sans', 'Noto Sans CJK SC')
    q.APP.setFont(QFont('Noto Sans'))
    os.environ['LANGUAGE'] = 'zh_CN'
    with open(q.ROOT / 'agent/assistant/app/po/zh_CN/rungic-voice-assistant.po', 'rb') as f:
        catalog = read_po(f)

    def tr(context, text, plural=None, n=None):
        message = catalog.get((text, plural) if plural else text, context=context)
        if message is None or not message.string:
            return text if n is None or n == 1 else plural
        return message.string[0] if isinstance(message.string, tuple) else message.string

    class ZhI18n(q.I18n):
        """KLocalizedQmlContext with the app's Simplified Chinese catalog."""
        @q.arities(str)
        def i18n(self, text, *args): return q.fill(tr(None, text), args)

        @q.arities(str, str)
        def i18nc(self, context, text, *args): return q.fill(tr(context, text), args)

        @q.arities(str, str, str, 'QVariant')
        def i18ncp(self, context, singular, plural, n, *args): return q.fill(tr(context, singular, plural, n), (n, *args))

    stage = q.Stage()
    engine = stage.engine()
    zh = ZhI18n(engine)
    engine.rootContext().setContextObject(zh)
    engine._i18n = zh
    first = 'SettingsPage.qml' if screen == 'settings' else 'LinkPairPage.qml'
    app = Page(stage, engine, first)
    app.root.setProperty('width', 360)
    app.root.setProperty('height', 800)
    q.js(engine, app.root, f'settings.theme = "{look}"')
    if screen == 'settings':
        app.reply('Setup', {'codex': {'installed': True, 'version': '0.159.2', 'update': {}}, 'preferences': {},
                            'account': {'type': 'chatgpt', 'planType': 'plus'}, 'accountStatus': 'ready',
                            'key': {'set': True, 'masked': 'sk-…a1b2'}, 'desktop': {'mode': 'codex'}, 'version': '0.5.3'})
        app.reply('Models', {'models': [], 'known': True, 'effective': {'name': 'gpt-5.2', 'effort': 'medium'}})
        app.reply('LinkPeers', {'running': True, 'peers': COMPUTERS})
        flick = [i for i in q.items(app.page('SettingsPage')) if i.inherits('QQuickFlickable')][0]
        flick.setProperty('contentY', 260)          # the new group, below Codex and the API key
    elif screen == 'busy':
        app.reply('LinkOpen', {'error': {'code': 'busy', 'message': 'another pairing prompt is open'}})
    else:
        app.reply('LinkOpen', OPENED)
        if screen not in ('waiting', 'computer', 'remove'):
            app.event(ASK)
        if screen == 'confirmed':
            q.click(app.button('一致'))
        elif screen == 'paired':
            q.click(app.button('一致'))
            app.event(ended('paired'))
            app.reply('LinkPeers', {'running': True, 'peers': [{**COMPUTERS[0], 'id': '12' * 32, 'name': ASK['name'], 'pairedAt': NOW_MS,
                                                               'lastSeen': NOW_MS, 'online': True}] + COMPUTERS})
        elif screen == 'mismatch':
            q.click(app.button('不一致'))
        elif screen in ('timeout', 'left'):
            app.event(ended('failed', reason=screen))
        elif screen in ('computer', 'remove'):
            q.click(app.button('办公室的 Mac mini'))
            if screen == 'remove':
                q.spin(0.8)
                q.click(app.button('移除这台电脑'))
    q.spin(1.0)
    image = app.root.grabWindow()
    image.save(str(out))
    for w in engine._warnings:
        print('warning:', w, file=sys.stderr)
    print(out, image.width(), image.height())


def shots(out, fonts):
    out.mkdir(parents=True, exist_ok=True)
    for n, screen in enumerate(SHOTS, 1):
        for look in ('light', 'dark'):
            subprocess.run([sys.executable, __file__, '_shot', str(out / f'pair-{n:02d}-{screen}-{look}.png'), screen, look, fonts],
                           check=True)


if __name__ == '__main__':
    if len(sys.argv) > 2 and sys.argv[1] == '_shot':
        shot(Path(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5])
    elif len(sys.argv) > 1 and sys.argv[1] == 'shots':
        shots(Path(os.environ['RL_SHOTS']), os.environ['RL_FONTS'])
    else:
        unittest.main()

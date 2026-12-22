#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""MOCK, NOT WIRED: pictures of the phone's 「连接电脑」 mock-ups (this directory), light and dark.

  .work/venv/bin/python agent/workspace/rungic_link/mock/render_phone.py OUT --fonts DIR

Loads Shot.qml with the Agent app's real QML and the design system through tools/tests/assistant_qml.py
(its stand-ins for AgentClient, KI18n and the design system's C++ types), the app's Simplified Chinese
catalog (agent/assistant/app/po/zh_CN, read with Babel) for the real settings page, offscreen with the
software renderer, at 360 × 800 logical pixels and scale 3 (1080 × 2400, the phone's screen: docs/121
`screenshot`, docs/85 short side / 360). DIR holds Noto Sans, Noto Sans CJK SC and Noto Sans Mono (the
files test/screens_test.dart of the desktop app uses). One process per picture. Writes
OUT/phone-<n>-<screen>-<look>.png.
"""
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[3]
SCREENS = ['settings', 'waiting', 'request', 'paired', 'mismatch', 'timeout', 'computer']
SETUP = {'codex': {'installed': True, 'version': '0.159.2', 'update': {}}, 'preferences': {},
         'account': {'type': 'chatgpt', 'planType': 'plus'}, 'accountStatus': 'ready',
         'key': {'set': True, 'masked': 'sk-…a1b2'}, 'desktop': {'mode': 'codex'}, 'version': '0.5.3'}
MODELS = {'models': [], 'known': True, 'effective': {'name': 'gpt-5.2', 'effort': 'medium'}}


def one(out, screen, look, fonts):
    os.environ['QT_SCALE_FACTOR'] = '3'
    os.environ['LANGUAGE'] = 'zh_CN'
    sys.path.insert(0, str(ROOT / 'tools/tests'))
    import assistant_qml as q
    from babel.messages.pofile import read_po
    from PySide6.QtCore import QUrl
    from PySide6.QtGui import QFont, QFontDatabase
    from PySide6.QtQuick import QQuickWindow  # noqa: F401  (the root object as a QQuickWindow: grabWindow)

    for f in sorted(Path(fonts).iterdir()):
        QFontDatabase.addApplicationFont(str(f))
    QFont.insertSubstitution('Noto Sans', 'Noto Sans CJK SC')
    q.APP.setFont(QFont('Noto Sans'))

    with open(ROOT / 'agent/assistant/app/po/zh_CN/rungic-voice-assistant.po', 'rb') as f:
        catalog = read_po(f)

    def tr(context, text):
        message = catalog.get(text, context=context)
        return message.string if message is not None and message.string else text

    class ZhI18n(q.I18n):
        """The stand-in's i18n with the app's own translations (what KLocalizedQmlContext gives)."""
        @q.arities(str)
        def i18n(self, text, *args): return q.fill(tr(None, text), args)

        @q.arities(str, str)
        def i18nc(self, context, text, *args): return q.fill(tr(context, text), args)

    stage = q.Stage()
    engine = stage.engine()
    zh = ZhI18n(engine)
    engine.rootContext().setContextObject(zh)
    engine._i18n = zh
    engine.setInitialProperties({'look': look, 'screen': screen})
    engine.load(QUrl.fromLocalFile(str(HERE / 'Shot.qml')))
    if not engine.rootObjects():
        raise SystemExit('Shot.qml did not load:\n' + '\n'.join(engine._warnings))
    window = engine.rootObjects()[0]
    q.spin(0.3)
    q.send(engine, 'replied', 'Setup', SETUP)
    q.send(engine, 'replied', 'Models', MODELS)
    q.spin(1.2)
    image = window.grabWindow()
    image.save(str(out))
    for w in engine._warnings:
        print('warning:', w, file=sys.stderr)
    print(out, image.width(), image.height())


def main():
    import argparse
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('out', type=Path)
    parser.add_argument('--fonts', required=True)
    parser.add_argument('--screen', help='comma-separated (default: all)')
    a = parser.parse_args()
    a.out.mkdir(parents=True, exist_ok=True)
    names = a.screen.split(',') if a.screen else SCREENS
    for name in names:
        n = SCREENS.index(name) + 1
        for look in ('light', 'dark'):
            subprocess.run([sys.executable, __file__, '_one', str(a.out / f'phone-{n}-{name}-{look}.png'), name, look, a.fonts],
                           check=True)


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == '_one':
        one(Path(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5])
    else:
        main()

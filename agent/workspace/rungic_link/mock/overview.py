#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""MOCK, NOT WIRED: one overview sheet per side of the pairing mock-ups, the steps in order with a
short caption each, light above dark (phone) or light beside dark (Mac).

  .work/venv/bin/python agent/workspace/rungic_link/mock/overview.py SHOTS --fonts DIR

SHOTS has phone/ (render_phone.py) and mac/ (apps/rungic_link_desktop/test/mock_pair); writes
SHOTS/overview-phone.png and SHOTS/overview-mac.png. Drawn with Qt (QPainter), fonts from DIR.
"""
import argparse
import os
import sys
from pathlib import Path

PHONE = [
    ('settings', '1 设置里多一行「连接电脑」'),
    ('waiting', '2 打开这页，电脑才能连；\n下面是已连接的电脑'),
    ('request', '3 电脑来连：对数字，\n选允许什么，点「一致」'),
    ('paired', '4 两边都点「一致」：连上了'),
    ('mismatch', '5 没连上：数字不一致'),
    ('timeout', '6 没连上：2 分钟没确认'),
    ('computer', '7 已连接的电脑：\n改允许的功能，或移除'),
]
MAC = [
    ('menu', '1  点左上角的手机：切换手机，或「添加手机」'),
    ('choose', '2  添加手机：选局域网里找到的手机，或填地址（已添加的不能再选）'),
    ('compare', '3  两边对 6 位数字，一样就点「一致」'),
    ('waiting', '4  等手机上也点「一致」'),
    ('paired', '5  连上了：换成新手机，原来的手机还在菜单里'),
]


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('shots', type=Path)
    parser.add_argument('--fonts', required=True)
    a = parser.parse_args()
    os.environ.setdefault('QT_QPA_PLATFORM', 'offscreen')
    from PySide6.QtCore import QRectF, Qt
    from PySide6.QtGui import QColor, QFont, QFontDatabase, QGuiApplication, QImage, QPainter
    app = QGuiApplication.instance() or QGuiApplication(sys.argv[:1])  # noqa: F841
    for f in sorted(Path(a.fonts).iterdir()):
        QFontDatabase.addApplicationFont(str(f))
    QFont.insertSubstitution('Noto Sans', 'Noto Sans CJK SC')

    def font(size, bold=False):
        f = QFont('Noto Sans')
        f.setPixelSize(size)
        f.setWeight(QFont.Weight.DemiBold if bold else QFont.Weight.Normal)
        return f

    ground, ink, dim = QColor('#e8e9ea'), QColor('#232629'), QColor('#5e6975')

    def sheet(out, title, note, cells, columns, cell_w, cell_h, caption_h, caption_size):
        """cells: [(image path, caption or None)], row by row, `columns` per row."""
        pad, gap, head = 48, 32, 150
        rows = (len(cells) + columns - 1) // columns
        width = pad * 2 + columns * cell_w + (columns - 1) * gap
        height = head + rows * (caption_h + cell_h + gap) + pad
        image = QImage(width, height, QImage.Format.Format_RGB32)
        image.fill(ground)
        p = QPainter(image)
        p.setRenderHint(QPainter.RenderHint.Antialiasing)
        p.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
        p.setPen(ink)
        p.setFont(font(44, True))
        p.drawText(QRectF(pad, 30, width - 2 * pad, 60), Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter, title)
        p.setPen(dim)
        p.setFont(font(26))
        p.drawText(QRectF(pad, 92, width - 2 * pad, 40), Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignVCenter, note)
        for i, (path, caption) in enumerate(cells):
            r, c = divmod(i, columns)
            x = pad + c * (cell_w + gap)
            y = head + r * (caption_h + cell_h + gap)
            if caption:
                p.setPen(ink)
                p.setFont(font(caption_size))
                p.drawText(QRectF(x, y, cell_w, caption_h - 8),
                           Qt.AlignmentFlag.AlignLeft | Qt.AlignmentFlag.AlignBottom | Qt.TextFlag.TextWordWrap, caption)
            shot = QImage(str(path))
            if shot.isNull():
                raise SystemExit(f'missing {path}')
            p.drawImage(QRectF(x, y + caption_h, cell_w, cell_h), shot)
            p.setPen(QColor('#c4c6c8'))
            p.drawRect(QRectF(x, y + caption_h, cell_w, cell_h))
        p.end()
        image.save(str(out))
        print(out, image.width(), image.height())

    phone = a.shots / 'phone'
    cells = []
    for look in ('light', 'dark'):
        for n, (name, caption) in enumerate(PHONE, 1):
            cells.append((phone / f'phone-{n}-{name}-{look}.png', caption if look == 'light' else None))
    sheet(a.shots / 'overview-phone.png', '手机：设置 › 连接电脑（样稿，未接线）',
          '上排浅色，下排深色。手机屏幕 1080×2400，这里缩小到三分之一。数据是假的。', cells, len(PHONE), 360, 800, 84, 24)

    mac = a.shots / 'mac'
    cells = []
    for n, (name, caption) in enumerate(MAC, 1):
        for look in ('light', 'dark'):
            cells.append((mac / f'mac-{n}-{name}-{look}.png', caption if look == 'light' else ' '))
    sheet(a.shots / 'overview-mac.png', 'Mac：一台电脑连多台手机（样稿，未接线）',
          '左浅色，右深色。主窗口 1100×720（含标题栏 1100×752），这里按 1 倍显示。数据是假的。', cells, 2, 1100, 720, 56, 28)


if __name__ == '__main__':
    main()

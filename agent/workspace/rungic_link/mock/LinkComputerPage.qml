// SPDX-License-Identifier: GPL-2.0-or-later
// MOCK, NOT WIRED (design round, 2026-12-22): one paired computer, opened from 「连接电脑」's list:
// whether it is online, what it may use (the gateway's `grant`, i.e. `rungic-link allow/deny`), and
// 移除 (the gateway's `forget`). Fixture data only.
import QtQuick
import QtQuick.Layouts
import com.rungic.design
import com.rungic.voiceassistant

SettingsFrame {
    id: page
    property var computer: ({ name: "Kevin 的 MacBook Pro", online: true, route: "局域网", paired: "12月18日",
                              grants: ["sms", "calls", "desktop"] })
    title: computer.name

    Item { implicitHeight: 8 }
    ListGroup {
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        ListRow { text: "状态"; value: page.computer.online ? "在线 · " + page.computer.route : "不在线"; dot: page.computer.online ? "positive" : "" }
        ListRow { text: "配对时间"; value: page.computer.paired }
    }
    SectionLabel { Layout.fillWidth: true; text: "允许这台电脑" }
    ListGroup {
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        ToggleRow { text: "短信"; checked: page.computer.grants.includes("sms") }
        ToggleRow { text: "电话"; checked: page.computer.grants.includes("calls") }
        ToggleRow { text: "远程桌面"; subtitle: "在电脑上操作手机的桌面"; checked: page.computer.grants.includes("desktop") }
        ToggleRow { text: "Android 画面与控制"; subtitle: "手机里所有应用的内容都会在电脑上看到"; checked: page.computer.grants.includes("android") }
    }
    Note {
        Layout.fillWidth: true
        Layout.leftMargin: Theme.gutter
        Layout.rightMargin: Theme.gutter
        Layout.topMargin: 12
        text: "关掉一项，电脑上正在用的马上断开。"
    }
    Item { implicitHeight: 24 }

    footer: [
        SecondaryButton {
            Layout.fillWidth: true
            negative: true
            text: "移除这台电脑"
        }
    ]
}

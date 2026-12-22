// SPDX-License-Identifier: GPL-2.0-or-later
// MOCK, NOT WIRED: one picture of the 「连接电脑」 mock-ups (render_phone.py), in a window the size
// of the phone's screen in logical pixels. The Agent app's real SettingsPage, SettingsFrame and the
// design system's controls; only the pages in this directory and their fixture data are new.
//   screen: settings | waiting | request | paired | mismatch | timeout | computer
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as QQC2
import com.rungic.design
import com.rungic.voiceassistant

QQC2.ApplicationWindow {
    id: window
    property string look: "light"
    property string screen: "waiting"
    // What SettingsPage reads from the app's window (Main.qml's QML Settings).
    property QtObject settings: QtObject { property string theme: window.look }
    width: 360
    height: 800
    visible: true
    color: Theme.background
    Component.onCompleted: Theme.mode = look

    QQC2.StackView {
        id: stack
        anchors.fill: parent
        initialItem: window.screen === "settings" ? settingsEntry
            : window.screen === "computer" ? computerPage : pairPage
    }

    Component { id: pairPage; LinkPairPage { stage: window.screen } }
    Component { id: computerPage; LinkComputerPage {} }

    // The real settings page with the one new row: 「连接电脑」 in its own group after OpenAI API.
    Component {
        id: settingsEntry
        SettingsPage {
            SectionLabel { id: linkLabel; Layout.fillWidth: true; text: "电脑" }
            ListGroup {
                id: linkGroup
                Layout.fillWidth: true
                Layout.leftMargin: Theme.groupMargin
                Layout.rightMargin: Theme.groupMargin
                ListRow { text: "连接电脑"; value: "2 台"; accessory: "chevron" }
            }
            // Declared here they come last; the mock moves them up, after the OpenAI API group.
            Component.onCompleted: {
                const column = linkGroup.parent
                const items = Array.from(column.children).filter(i => i !== linkLabel && i !== linkGroup)
                items.splice(4, 0, linkLabel, linkGroup)
                column.children = items
            }
        }
    }
}

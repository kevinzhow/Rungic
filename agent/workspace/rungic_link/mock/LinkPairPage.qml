// SPDX-License-Identifier: GPL-2.0-or-later
// MOCK, NOT WIRED (design round for Kevin, 2026-12-22): the phone's 「连接电脑」 page (docs/123 §4).
// Fixture data only: nothing here talks to rungic-link. Rendered by render_phone.py; production
// would put this page in the Agent app's settings (agent/assistant/app/qml) with i18nc strings and
// a client of the gateway's control socket (gateway.py `pair`/`confirm`/`peers`/`forget`/`grant`).
//
// stage: "waiting"  the page is open, so computers may pair; this phone's name and address, the
//                   paired computers
//        "request"  a computer started pairing: its name, the six digits, what it may use, 一致/不一致
//        "paired"   both sides said 一致
//        "mismatch" the person said 不一致 here (or on the computer)
//        "timeout"  nobody confirmed within 120 s
import QtQuick
import QtQuick.Layouts
import com.rungic.design
import com.rungic.voiceassistant

SettingsFrame {
    id: page
    title: "连接电脑"
    property string stage: "waiting"
    property string phoneName: "G100"
    property string address: "192.168.31.86"
    property var request: ({ name: "Kevin 的 MacBook Air", code: "482913" })
    // The gateway's `peers` (peers.json) as the page would show them.
    property var computers: [
        { name: "Kevin 的 MacBook Pro", online: true, grants: ["sms", "calls", "desktop"] },
        { name: "办公室 Mac mini", online: false, seen: "3 天前", grants: ["sms", "calls"] }
    ]
    readonly property var grantNames: ({ sms: "短信", calls: "电话", desktop: "远程桌面", android: "Android 画面与控制" })
    function grantList(grants) { return grants.map(g => grantNames[g]).join("、") }
    readonly property bool failed: stage === "mismatch" || stage === "timeout"

    // A settings page's status block (CodexPage.qml's: a 72 px circle on the fill, the hero title,
    // a dim line), written inline as CodexPage does.
    component Status: ColumnLayout {
        id: status
        property string icon
        property color iconColor: Theme.text
        property bool busy: false
        property alias heading: headingText.text
        property alias detail: detailText.text
        Layout.fillWidth: true
        Layout.topMargin: 20
        Layout.leftMargin: 32
        Layout.rightMargin: 32
        spacing: 10
        Rectangle {
            Layout.alignment: Qt.AlignHCenter
            Layout.preferredWidth: 72
            Layout.preferredHeight: 72
            radius: 36
            color: Theme.fill
            Icon {
                anchors.centerIn: parent
                visible: !status.busy
                name: status.icon
                color: status.iconColor
                implicitWidth: Theme.iconHero
                implicitHeight: Theme.iconHero
            }
            BusyRing {
                anchors.centerIn: parent
                visible: status.busy
                implicitWidth: Theme.iconHero
                implicitHeight: Theme.iconHero
            }
        }
        Text {
            id: headingText
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            font.family: Theme.fontFamily
            font.pixelSize: Theme.heroSize
            font.weight: Font.DemiBold
            color: Theme.text
        }
        Text {
            id: detailText
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            font.family: Theme.fontFamily
            font.pixelSize: Theme.metaSize
            lineHeight: Theme.metaLine
            lineHeightMode: Text.FixedHeight
            color: Theme.dim
        }
    }

    // ---- waiting -------------------------------------------------------------------------------
    Status {
        visible: page.stage === "waiting"
        busy: true
        heading: "等电脑来连接"
        detail: "在电脑上打开 Rungic Link，点「添加手机」，选「" + page.phoneName + "」。离开这一页，电脑就不能再连接。"
    }
    Item { visible: page.stage === "waiting"; implicitHeight: 20 }
    ListGroup {
        visible: page.stage === "waiting"
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        ListRow { text: "这台手机"; value: page.phoneName }
        ListRow { text: "手机地址"; value: page.address; subtitle: "电脑上没找到这台手机时，填这个地址" }
    }

    // ---- request -------------------------------------------------------------------------------
    Status {
        visible: page.stage === "request"
        icon: "phone"
        heading: page.request.name + " 想连接这台手机"
        detail: "电脑上显示的数字和下面一样吗？2 分钟内不确认会自动取消。"
    }
    Text {
        visible: page.stage === "request"
        Layout.fillWidth: true
        Layout.topMargin: 16
        Layout.bottomMargin: 4
        horizontalAlignment: Text.AlignHCenter
        text: page.request.code.slice(0, 3) + " " + page.request.code.slice(3)
        font.family: Theme.monoFamily
        font.pixelSize: Theme.headingSize
        font.weight: Font.DemiBold
        color: Theme.text
        Accessible.name: "配对数字 " + page.request.code.split("").join(" ")
    }
    SectionLabel { visible: page.stage === "request"; Layout.fillWidth: true; text: "允许这台电脑" }
    ListGroup {
        visible: page.stage === "request"
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        ToggleRow { text: "短信"; checked: true }
        ToggleRow { text: "电话"; checked: true }
        ToggleRow { text: "远程桌面"; subtitle: "在电脑上操作手机的桌面"; checked: true }
        ToggleRow { text: "Android 画面与控制"; subtitle: "手机里所有应用的内容都会在电脑上看到"; checked: false }
    }

    // ---- paired / failed -----------------------------------------------------------------------
    Status {
        visible: page.stage === "paired"
        icon: "check"
        iconColor: Theme.positive
        heading: "已连接 " + page.request.name
        detail: "这台电脑现在可以用短信、电话和远程桌面。随时可以在下面更改或移除。"
    }
    Status {
        visible: page.failed
        icon: "alert"
        iconColor: Theme.negative
        heading: "没有连接"
        detail: page.stage === "mismatch"
            ? "数字不一致，没有连上 " + page.request.name + "。如果不是你在连接，不用理会。"
            : "2 分钟内没有确认，已经取消。要连接的话，在电脑上重新添加这台手机。"
    }

    // ---- the paired computers (waiting and paired) ---------------------------------------------
    SectionLabel {
        visible: page.stage === "waiting" || page.stage === "paired"
        Layout.fillWidth: true
        text: "已连接的电脑"
    }
    ListGroup {
        visible: page.stage === "waiting" || page.stage === "paired"
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        Repeater {
            model: page.stage === "paired"
                ? [{ name: page.request.name, online: true, grants: ["sms", "calls", "desktop"] }].concat(page.computers)
                : page.computers
            ListRow {
                required property var modelData
                text: modelData.name
                subtitle: (modelData.online ? "在线" : modelData.seen + "连过") + " · " + page.grantList(modelData.grants)
                dot: modelData.online ? "positive" : ""
                accessory: "chevron"
            }
        }
    }
    Item { implicitHeight: 24 }

    footer: [
        PrimaryButton {
            Layout.fillWidth: true
            visible: page.stage !== "waiting"
            text: page.stage === "request" ? "一致" : page.stage === "paired" ? "完成" : "知道了"
        },
        SecondaryButton {
            Layout.fillWidth: true
            visible: page.stage === "request"
            text: "不一致"
        }
    ]
}

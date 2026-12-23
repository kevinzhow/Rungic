// SPDX-License-Identifier: GPL-2.0-or-later
// A paired computer, opened from 连接电脑's list (docs/123 §4): whether it is online, when it was
// paired, what it may use (each switch is the gateway's `grant`, as `rungic-link allow/deny`;
// stopping one cuts what the computer has open), and 移除 (the gateway's `forget`: its connections
// end at once). Opening this page leaves 连接电脑, so computers can't pair meanwhile.
import QtQuick
import QtQuick.Layouts
import com.rungic.design
import com.rungic.voiceassistant
import "link.js" as Link

SettingsFrame {
    id: page
    readonly property var tr: (context, text, ...args) => i18nc(context, text, ...args)
    property var computer: ({})
    property var grants: ["sms", "calls", "desktop", "android"]
    property bool working: false
    property string error: ""
    title: computer.name || ""

    function change(grant, allow) {
        page.working = true
        page.error = ""
        AgentClient.request("LinkGrant", [JSON.stringify({ peer: page.computer.id, grant: grant, allow: allow })])
    }
    Connections {
        target: AgentClient
        function onReplied(method, json) {
            const r = JSON.parse(json)
            if (method === "LinkGrant" && page.working) {
                page.working = false
                if (r.error) {
                    page.error = r.error.message || r.error.code
                    // The switch shows what is allowed, not where the finger left it.
                    for (let i = 0; i < switches.count; i++) switches.itemAt(i).checked = switches.itemAt(i).modelData.allowed
                } else if (r.peer && r.peer.id === page.computer.id) page.computer = Object.assign({}, page.computer, { grants: r.peer.grants })
            } else if (method === "LinkForget" && page.working) {
                page.working = false
                if (r.error) page.error = r.error.message || r.error.code
                else page.back()
            }
        }
    }

    Item { implicitHeight: 8 }
    ListGroup {
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        ListRow {
            text: i18nc("@label a computer's state", "State")
            value: Link.seen(page.tr, page.computer)
            dot: page.computer.online ? "positive" : ""
        }
        ListRow {
            visible: !!page.computer.pairedAt
            text: i18nc("@label", "Paired")
            value: page.computer.pairedAt ? new Date(page.computer.pairedAt).toLocaleDateString(Qt.locale(), Locale.ShortFormat) : ""
        }
    }
    SectionLabel { Layout.fillWidth: true; text: i18nc("@title:group", "Allow this computer") }
    ListGroup {
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        Repeater {
            id: switches
            model: page.grants.map(g => ({ grant: g, allowed: (page.computer.grants || []).indexOf(g) >= 0 }))
            ToggleRow {
                required property var modelData
                text: Link.grantName(page.tr, modelData.grant)
                subtitle: Link.grantDetail(page.tr, modelData.grant)
                checked: modelData.allowed
                enabled: !page.working
                onSwitched: on => page.change(modelData.grant, on)
            }
        }
    }
    Note {
        Layout.fillWidth: true
        Layout.leftMargin: Theme.gutter
        Layout.rightMargin: Theme.gutter
        Layout.topMargin: 12
        tone: page.error !== "" ? "negative" : ""
        text: page.error !== "" ? page.error : i18nc("@info", "Turning one off ends what the computer is using it for at once.")
    }
    Item { implicitHeight: 24 }

    footer: [
        SecondaryButton {
            Layout.fillWidth: true
            negative: true
            enabled: !page.working
            text: i18nc("@action:button", "Remove this computer")
            onClicked: {
                page.working = true
                page.error = ""
                AgentClient.request("LinkForget", [page.computer.id])
            }
        }
    ]
}

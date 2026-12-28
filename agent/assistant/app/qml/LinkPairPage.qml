// SPDX-License-Identifier: GPL-2.0-or-later
// 连接电脑 (docs/123 §4, “手机上的配对页”): while this page is on screen computers may pair with the
// phone; leaving it ends that. Opening it turns Rungic Link on when it is off. A computer that
// starts pairing shows its name, the six digits and what it may use (Android's screen not ticked,
// docs/124 D4); 一致 / 不一致 answer it. Below: the paired computers, each opening its own page.
// The service's Link* methods (rungic_voice_agent.py → rungic_link/pairing_page.py) do the work;
// their events come as `link-pairing`.
//
// stage: "waiting"   nobody is pairing: how to start from the computer, this phone, the list
//        "request"   a computer started: its name, the digits, the grants, 一致 / 不一致
//        "confirmed" 一致 here, waiting for the computer's 一致
//        "paired"    both said 一致
//        "mismatch"  不一致 here
//        "timeout"   nobody confirmed within 2 minutes
//        "left"      the computer cancelled (its 不一致) or went away
//
// The Rungic helper app of this phone registers here too (docs/129 §7): a request without grants, so
// without "Allow this computer".
import QtQuick
import QtQuick.Layouts
import com.rungic.design
import com.rungic.voiceassistant
import "link.js" as Link

SettingsFrame {
    id: page
    readonly property var tr: (context, text, ...args) => i18nc(context, text, ...args)
    title: i18nc("@title", "Connect a computer")

    property string stage: "waiting"
    property bool opening: false
    property bool pairing: false                // pairing mode is on for this page
    property var problem: null                  // {code, message}: pairing mode could not be turned on
    property var info: ({})                     // LinkOpen's reply
    property var request: null                  // the `confirm` event being answered
    property var ticked: ({})                   // grant -> bool, for the request
    property var computers: []
    readonly property var grants: info.grants || ["sms", "calls", "desktop", "android"]
    readonly property bool failed: stage === "mismatch" || stage === "timeout" || stage === "left"

    function open() {
        if (page.opening || page.pairing) return
        page.opening = true
        page.problem = null
        AgentClient.request("LinkOpen")
    }
    function close() {
        if (!page.pairing && !page.opening) return
        page.pairing = false
        page.opening = false
        AgentClient.request("LinkClose")
    }
    function answer(accept) {
        if (!page.request) return
        const chosen = page.grants.filter(g => page.ticked[g] === true)
        AgentClient.request("LinkAnswer", [JSON.stringify({ request: page.request.request, accept: accept, grants: chosen })])
        page.stage = accept ? "confirmed" : "mismatch"
    }
    function tick(grant, on) {
        const t = Object.assign({}, page.ticked)
        t[grant] = on
        page.ticked = t
    }
    function backToWaiting() {
        page.request = null
        page.stage = "waiting"
    }
    // Answering the current request only: an older attempt of the same computer is replaced by its
    // newer one (the gateway says `superseded`), another request's end is not this one's.
    function current(e) { return page.request !== null && e.request === page.request.request }

    // On while the page is on screen: a page pushed over it (a computer's) or going back ends it.
    onVisibleChanged: visible ? open() : close()
    Component.onCompleted: if (visible) open()
    Component.onDestruction: close()

    Connections {
        target: AgentClient
        function onReplied(method, json) {
            const r = JSON.parse(json)
            if (method === "LinkOpen") {
                page.opening = false
                if (r.error) {
                    page.problem = r.error
                    return
                }
                if (!page.visible) {                    // left while it was being turned on
                    AgentClient.request("LinkClose")
                    return
                }
                page.pairing = true
                page.info = r
                page.computers = r.peers || []
            } else if (method === "LinkPeers" && r.peers) {
                page.computers = r.peers
            }
        }
        function onEvent(json) {
            const e = JSON.parse(json)
            if (e.type !== "link-pairing") return
            if (e.event === "confirm") {
                const t = {}
                for (const g of e.grants || []) t[g] = (page.info.optIn || ["android"]).indexOf(g) < 0
                page.ticked = t
                page.request = e
                page.stage = "request"
            } else if (e.event === "paired" && page.current(e)) {
                page.stage = "paired"
                AgentClient.request("LinkPeers")
            } else if (e.event === "failed" && page.current(e)) {
                if (e.reason === "superseded") page.backToWaiting()    // its newer attempt comes next
                else if (page.stage !== "mismatch")
                    page.stage = e.reason === "timeout" ? "timeout" : e.reason === "rejected" ? "mismatch" : "left"
            } else if (e.event === "gone" && page.current(e) && page.stage !== "mismatch") {
                page.stage = "left"
            } else if (e.event === "closed" && page.pairing) {
                page.pairing = false
                page.backToWaiting()
                page.problem = { code: "closed", message: "" }
            }
        }
    }

    // A settings page's status block, as CodexPage writes it: a 72 px circle on the fill, the hero
    // title, a dim line.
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
            visible: text !== ""
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            font.family: Theme.fontFamily
            font.pixelSize: Theme.metaSize
            lineHeight: Theme.metaLine
            lineHeightMode: Text.FixedHeight
            color: Theme.dim
        }
    }

    // ---- turning on, or could not --------------------------------------------------------------
    Status {
        visible: page.opening && !page.problem
        busy: true
        heading: i18nc("@info:status", "Turning on Rungic Link…")
    }
    Status {
        visible: page.problem !== null
        icon: "alert"
        iconColor: Theme.negative
        heading: !page.problem ? "" : page.problem.code === "busy" ? i18nc("@title", "Another pairing is open")
            : page.problem.code === "closed" ? i18nc("@title", "Rungic Link stopped")
            : page.problem.code === "not_installed" ? i18nc("@title", "Rungic Link isn't installed")
            : page.problem.code === "outdated" ? i18nc("@title", "Rungic Link needs an update")
            : i18nc("@title", "Rungic Link didn't start")
        detail: !page.problem ? "" : page.problem.code === "busy"
            ? i18nc("@info", "Something else on this phone is waiting for computers to pair, such as rungic-link pair in a terminal. Close it, then try again.")
            : page.problem.code === "closed" ? i18nc("@info", "Computers can't pair now. Try again.")
            : page.problem.code === "not_installed" || page.problem.code === "outdated"
            ? i18nc("@info", "Computers connect to this phone through Rungic Link. Install Rungic's latest update, then try again.")
            : page.problem.message
    }

    // ---- waiting -------------------------------------------------------------------------------
    readonly property bool waiting: page.pairing && !page.problem && page.stage === "waiting"
    Status {
        visible: page.waiting
        busy: true
        heading: i18nc("@title", "Waiting for a computer")
        detail: i18nc("@info %1 is the phone's name", "On the computer, open Rungic Link and choose “%1” under Connect phone. Once you leave this page, computers can't connect any more.",
                      page.info.shownName || "")
    }
    Note {
        visible: page.waiting && page.info.started === true
        Layout.fillWidth: true
        Layout.leftMargin: Theme.gutter
        Layout.rightMargin: Theme.gutter
        Layout.topMargin: 12
        text: i18nc("@info", "Rungic Link was off. It is on now and starts with the phone, so paired computers can reach it.")
    }
    Item { visible: page.waiting; implicitHeight: 20 }
    ListGroup {
        visible: page.waiting
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        ListRow { text: i18nc("@label", "This phone"); value: page.info.shownName || "" }
        ListRow {
            visible: (page.info.addresses || []).length > 0
            text: i18nc("@label", "Phone address")
            value: (page.info.addresses || []).map(a => page.info.port && page.info.port !== 47390 ? a + ":" + page.info.port : a).join(", ")
            valueMono: true
            subtitle: i18nc("@info", "Type this on the computer if it doesn't find the phone")
        }
    }

    // ---- a computer asks -----------------------------------------------------------------------
    readonly property var asking: page.request || ({ name: "", code: "      ", grants: [] })
    Status {
        visible: page.stage === "request" || page.stage === "confirmed"
        icon: "phone"
        busy: page.stage === "confirmed"
        heading: page.stage === "confirmed" ? i18nc("@title", "Waiting for the computer")
            : i18nc("@title %1 is a computer's name", "%1 wants to connect to this phone", page.asking.name)
        detail: page.stage === "confirmed"
            ? i18nc("@info %1 is a computer's name", "Tap Match on %1 too.", page.asking.name)
            : i18nc("@info", "Does the computer show the same digits as below? If nobody confirms within 2 minutes, it is cancelled.")
    }
    Text {
        visible: page.stage === "request" || page.stage === "confirmed"
        Layout.fillWidth: true
        Layout.topMargin: 16
        Layout.bottomMargin: 4
        horizontalAlignment: Text.AlignHCenter
        text: page.asking.code.slice(0, 3) + " " + page.asking.code.slice(3)
        font.family: Theme.monoFamily
        font.pixelSize: Theme.headingSize
        font.weight: Font.DemiBold
        color: Theme.text
        Accessible.name: i18nc("@info for the screen reader; %1 is the digits, spaced", "Pairing digits %1", page.asking.code.split("").join(" "))
    }
    readonly property var offered: page.grants.filter(g => (page.asking.grants || []).indexOf(g) >= 0)
    SectionLabel {
        visible: page.stage === "request" && page.offered.length > 0
        Layout.fillWidth: true
        text: i18nc("@title:group", "Allow this computer")
    }
    ListGroup {
        visible: page.stage === "request" && page.offered.length > 0
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        Repeater {
            model: page.offered
            ToggleRow {
                required property string modelData
                text: Link.grantName(page.tr, modelData)
                subtitle: Link.grantDetail(page.tr, modelData)
                checked: page.ticked[modelData] === true
                onSwitched: on => page.tick(modelData, on)
            }
        }
    }

    // ---- how it ended --------------------------------------------------------------------------
    Status {
        visible: page.stage === "paired"
        icon: "check"
        iconColor: Theme.positive
        heading: i18nc("@title %1 is a computer's name", "Connected to %1", page.asking.name)
        detail: page.offered.length === 0 ? "" : i18nc("@info %1 lists what the computer may use", "The computer may now use: %1. You can change this or remove it below at any time.",
                      Link.grantList(page.tr, page.grants, page.grants.filter(g => page.ticked[g] === true)))
    }
    Status {
        visible: page.failed
        icon: "alert"
        iconColor: Theme.negative
        heading: i18nc("@title", "Not connected")
        detail: page.stage === "mismatch"
            ? i18nc("@info %1 is a computer's name", "The digits didn't match, so %1 isn't connected. If it wasn't you connecting, you can ignore this.", page.asking.name)
            : page.stage === "timeout"
            ? i18nc("@info", "Nobody confirmed within 2 minutes, so it was cancelled. To connect, add this phone again on the computer.")
            : i18nc("@info %1 is a computer's name", "%1 cancelled or went away before both sides confirmed. To connect, add this phone again on the computer.", page.asking.name)
    }

    // ---- the paired computers (waiting and paired) ---------------------------------------------
    SectionLabel {
        visible: (page.waiting || page.stage === "paired") && page.computers.length > 0
        Layout.fillWidth: true
        text: i18nc("@title:group", "Connected computers")
    }
    ListGroup {
        visible: (page.waiting || page.stage === "paired") && page.computers.length > 0
        Layout.fillWidth: true
        Layout.leftMargin: Theme.groupMargin
        Layout.rightMargin: Theme.groupMargin
        Repeater {
            model: page.computers
            ListRow {
                required property var modelData
                text: modelData.name
                subtitle: Link.seen(page.tr, modelData) + " · " + Link.grantList(page.tr, page.grants, modelData.grants)
                dot: modelData.online ? "positive" : ""
                accessory: "chevron"
                onClicked: page.push("LinkComputerPage.qml", { computer: modelData, grants: page.grants })
            }
        }
    }
    Item { implicitHeight: 24 }

    footer: [
        PrimaryButton {
            Layout.fillWidth: true
            visible: page.stage === "request" || page.stage === "paired" || page.failed || page.problem !== null
            text: page.problem !== null ? i18nc("@action:button", "Try again")
                : page.stage === "request" ? i18nc("@action:button the digits are the same", "Match")
                : page.stage === "paired" ? i18nc("@action:button", "Done") : i18nc("@action:button", "OK")
            onClicked: {
                if (page.problem !== null) page.open()
                else if (page.stage === "request") page.answer(true)
                else if (page.stage === "paired") page.back()
                else page.backToWaiting()
            }
        },
        SecondaryButton {
            Layout.fillWidth: true
            visible: page.stage === "request" && page.problem === null
            text: i18nc("@action:button the digits are not the same", "Don't match")
            onClicked: page.answer(false)
        }
    ]
}

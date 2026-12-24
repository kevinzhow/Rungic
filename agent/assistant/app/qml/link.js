// SPDX-License-Identifier: GPL-2.0-or-later
// The words of Rungic Link's pages (连接电脑 and a paired computer, docs/123 §4), shared by both:
// what each grant lets a computer do, and when it was last connected. The gateway gives grant ids
// (rungic_link/protocol.py GRANTS); i18nc is the page's own, passed in (a library has no context).
.pragma library

function grantName(i18nc, grant) {
    switch (grant) {
    case "sms": return i18nc("@option:check what a paired computer may use", "Text messages")
    case "calls": return i18nc("@option:check what a paired computer may use", "Calls")
    case "desktop": return i18nc("@option:check what a paired computer may use", "Remote desktop")
    case "android": return i18nc("@option:check what a paired computer may use", "Android screen and control")
    default: return grant
    }
}

function grantDetail(i18nc, grant) {
    switch (grant) {
    case "desktop": return i18nc("@info the remote desktop grant", "Use the phone's desktop from the computer")
    case "android": return i18nc("@info the Android screen grant", "Everything any app on the phone shows is seen on the computer")
    default: return ""
    }
}

// "Text messages, Calls" in the order the gateway lists grants; "Nothing" for none.
function grantList(i18nc, order, grants) {
    const names = (order || []).filter(g => (grants || []).indexOf(g) >= 0).map(g => grantName(i18nc, g))
    return names.length ? names.join(i18nc("@info separator between grants", ", ")) : i18nc("@info a computer allowed nothing", "Nothing")
}

// A computer's state in one line: online, or when it was last connected.
function seen(i18nc, computer, now) {
    if (computer.online) return i18nc("@info a paired computer", "Online")
    if (!computer.lastSeen) return i18nc("@info a paired computer", "Not connected yet")
    const when = new Date(computer.lastSeen)
    const today = new Date(now || Date.now()).toDateString() === when.toDateString()
    const short = 1                         // Locale.ShortFormat (no Locale type in a library)
    return i18nc("@info a paired computer; %1 is a time or a date", "Last connected %1",
                 today ? when.toLocaleTimeString(Qt.locale(), short) : when.toLocaleDateString(Qt.locale(), short))
}

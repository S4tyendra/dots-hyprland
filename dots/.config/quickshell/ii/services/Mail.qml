pragma Singleton
pragma ComponentBehavior: Bound

import qs.modules.common
import qs.services
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Multi-account IMAP mail via scripts/mail/maild.py (IMAP IDLE push, no polling).
 * Accounts: Config.options.mail.accounts; passwords from the Secret Service.
 */
Singleton {
    id: root

    readonly property var accounts: (Config.options.mail.accounts ?? []).map((a, i) => Object.assign({}, a, { id: a.id ?? a.user ?? `${i}` }))
    readonly property bool enabled: Config.ready && Config.options.mail.enable && accounts.length > 0
    readonly property string accountsJson: JSON.stringify(accounts)

    property var messagesByAccount: ({})   // id -> [items]
    property var unreadByAccount: ({})     // id -> int
    property var statusByAccount: ({})     // id -> { state, error }
    property var bodies: ({})              // "id:uid" -> { text, otp, loading }
    property double startedAt: 0
    property var lastOtp: null             // { account, uid, code, from, subject, time }
    property int totalUnread: Object.values(unreadByAccount).reduce((a, b) => a + b, 0)

    function accountName(id) {
        const a = accounts.find(a => a.id === id);
        return a?.name ?? a?.user ?? id;
    }

    function allMessages(filterAccount) {
        let out = [];
        for (const id in messagesByAccount) {
            if (filterAccount && filterAccount !== id) continue;
            for (const m of messagesByAccount[id]) out.push(Object.assign({ account: id }, m));
        }
        out.sort((a, b) => b.date - a.date);
        return out;
    }

    function load() {} // force singleton instantiation at startup

    function send(obj) {
        if (!daemon.running) return;
        daemon.write(JSON.stringify(obj) + "\n");
    }

    function _patch(account, uid, changes) {
        const list = (messagesByAccount[account] ?? []).map(m => m.uid === uid ? Object.assign({}, m, changes) : m);
        const copy = Object.assign({}, messagesByAccount);
        copy[account] = list;
        messagesByAccount = copy;
    }
    function _remove(account, uid) {
        const copy = Object.assign({}, messagesByAccount);
        copy[account] = (messagesByAccount[account] ?? []).filter(m => m.uid !== uid);
        messagesByAccount = copy;
    }
    function _adjustUnread(account, delta) {
        const copy = Object.assign({}, unreadByAccount);
        copy[account] = Math.max(0, (copy[account] ?? 0) + delta);
        unreadByAccount = copy;
    }

    function markSeen(account, uid, seen) {
        const msg = (messagesByAccount[account] ?? []).find(m => m.uid === uid);
        if (msg && msg.seen !== seen) _adjustUnread(account, seen ? -1 : 1);
        _patch(account, uid, { seen: seen });
        send({ cmd: seen ? "seen" : "unseen", account: account, uid: uid });
    }
    function archive(account, uid) {
        const msg = (messagesByAccount[account] ?? []).find(m => m.uid === uid);
        if (msg && !msg.seen) _adjustUnread(account, -1);
        _remove(account, uid);
        send({ cmd: "archive", account: account, uid: uid });
    }
    function remove(account, uid) {
        const msg = (messagesByAccount[account] ?? []).find(m => m.uid === uid);
        if (msg && !msg.seen) _adjustUnread(account, -1);
        _remove(account, uid);
        send({ cmd: "delete", account: account, uid: uid });
    }
    function markAllRead(account) {
        send({ cmd: "markAllRead", account: account ?? "" });
    }
    function refresh() {
        send({ cmd: "refresh" });
    }
    function loadBody(account, uid) {
        const key = `${account}:${uid}`;
        if (bodies[key] && !bodies[key].error) return;
        const copy = Object.assign({}, bodies);
        copy[key] = { loading: true, text: "", otp: null };
        bodies = copy;
        send({ cmd: "body", account: account, uid: uid });
    }
    function copyText(text) {
        Quickshell.clipboardText = text;
    }

    function handle(line) {
        let o;
        try { o = JSON.parse(line); } catch (e) { return; }
        if (o.type === "messages") {
            const m = Object.assign({}, messagesByAccount); m[o.account] = o.items; messagesByAccount = m;
            const u = Object.assign({}, unreadByAccount); u[o.account] = o.unread; unreadByAccount = u;
        } else if (o.type === "status") {
            const s = Object.assign({}, statusByAccount); s[o.account] = { state: o.state, error: o.error ?? "" }; statusByAccount = s;
        } else if (o.type === "body") {
            const b = Object.assign({}, bodies); b[`${o.account}:${o.uid}`] = { loading: false, text: o.text, otp: o.otp }; bodies = b;
        } else if (o.type === "otp") {
            lastOtp = Object.assign({ time: Date.now() }, o);
        }
    }

    function pushConfig() {
        send({ cmd: "config", otpAutoCopy: Config.options.mail.otpAutoCopy, notify: Config.options.mail.notify });
    }

    Connections {
        target: Config.options.mail
        function onOtpAutoCopyChanged() { root.pushConfig(); }
        function onNotifyChanged() { root.pushConfig(); }
    }

    // Network came back / switched: drop stale sockets and reconnect now instead of waiting for backoff
    Connections {
        target: Network
        function onNetworkNameChanged() { netDebounce.restart(); }
        function onEthernetChanged() { netDebounce.restart(); }
        function onWifiStatusChanged() { netDebounce.restart(); }
    }
    Timer {
        id: netDebounce
        interval: 3000
        // Ignore the property churn while Network initializes right after startup
        onTriggered: if (Date.now() - root.startedAt > 15000) root.send({ cmd: "reconnect" })
    }

    onAccountsJsonChanged: {
        if (daemon.running) daemon.running = false; // restart with new accounts
        messagesByAccount = ({});
        unreadByAccount = ({});
        statusByAccount = ({});
        restartTimer.restart();
    }

    Timer {
        id: restartTimer
        interval: 2000
        onTriggered: if (root.enabled && !daemon.running) daemon.running = true
    }

    Process {
        id: daemon
        running: root.enabled
        stdinEnabled: true
        command: ["python3", "-u", Quickshell.shellPath("scripts/mail/maild.py"), root.accountsJson, `${Config.options.mail.fetchCount}`]
        stdout: SplitParser {
            onRead: data => root.handle(data)
        }
        stderr: SplitParser {
            onRead: data => console.log("[Mail]", data)
        }
        onStarted: {
            root.startedAt = Date.now();
            root.pushConfig();
        }
        onExited: (code, status) => {
            if (root.enabled) restartTimer.restart();
        }
    }
}

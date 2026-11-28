pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell

/**
 * Mail tab: unified inbox for all IMAP accounts (Mail service).
 */
Item {
    id: root
    property string accountFilter: "" // "" = all accounts
    property string expandedKey: ""
    readonly property var messages: Mail.allMessages(root.accountFilter)
    readonly property bool multiAccount: Mail.accounts.length > 1

    function timeLabel(ts) {
        const d = new Date(ts * 1000);
        const now = new Date();
        if (d.toDateString() === now.toDateString())
            return Qt.formatTime(d, "hh:mm");
        const yesterday = new Date(now.getTime() - 86400000);
        if (d.toDateString() === yesterday.toDateString())
            return Translation.tr("Yesterday");
        if (d.getFullYear() === now.getFullYear())
            return Qt.formatDate(d, "d MMM");
        return Qt.formatDate(d, "d MMM yyyy");
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.margins: 8
        spacing: 8

        // ---- Header: account filter + actions ----
        RowLayout {
            Layout.fillWidth: true
            spacing: 4

            Flickable {
                Layout.fillWidth: true
                implicitHeight: 34
                contentWidth: accountRow.implicitWidth
                clip: true
                flickableDirection: Flickable.HorizontalFlick
                Row {
                    id: accountRow
                    spacing: 4
                    Repeater {
                        model: [{ id: "", name: Translation.tr("All") }, ...Mail.accounts]
                        delegate: RippleButton {
                            id: accChip
                            required property var modelData
                            readonly property int count: modelData.id === "" ? Mail.totalUnread : (Mail.unreadByAccount[modelData.id] ?? 0)
                            visible: modelData.id !== "" || root.multiAccount
                            toggled: root.accountFilter === modelData.id
                            implicitHeight: 34
                            implicitWidth: chipContent.implicitWidth + 24
                            buttonRadius: Appearance.rounding.full
                            colBackgroundToggled: Appearance.colors.colSecondaryContainer
                            colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover
                            onClicked: root.accountFilter = modelData.id
                            contentItem: RowLayout {
                                id: chipContent
                                anchors.centerIn: parent
                                spacing: 6
                                StyledText {
                                    text: accChip.modelData.name ?? accChip.modelData.user
                                    color: accChip.toggled ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                                }
                                Rectangle {
                                    visible: accChip.count > 0
                                    radius: Appearance.rounding.full
                                    color: Appearance.colors.colPrimary
                                    implicitHeight: 18
                                    implicitWidth: Math.max(18, countText.implicitWidth + 10)
                                    StyledText {
                                        id: countText
                                        anchors.centerIn: parent
                                        text: accChip.count > 999 ? "999+" : `${accChip.count}`
                                        font.pixelSize: Appearance.font.pixelSize.smallest
                                        color: Appearance.colors.colOnPrimary
                                    }
                                }
                            }
                        }
                    }
                }
            }

            IconToolbarButton {

                Layout.fillHeight: false
                implicitHeight: 34
                text: "password"
                toggled: Config.options.mail.otpAutoCopy
                onClicked: Config.options.mail.otpAutoCopy = !Config.options.mail.otpAutoCopy
                StyledToolTip {
                    text: Config.options.mail.otpAutoCopy ? Translation.tr("Auto-copy one-time codes: on") : Translation.tr("Auto-copy one-time codes: off")
                }
            }
            IconToolbarButton {
                Layout.fillHeight: false
                implicitHeight: 34
                text: "done_all"
                onClicked: Mail.markAllRead(root.accountFilter)
                StyledToolTip {
                    text: Translation.tr("Mark all as read")
                }
            }
            IconToolbarButton {
                Layout.fillHeight: false
                implicitHeight: 34
                text: "refresh"
                onClicked: Mail.refresh()
                StyledToolTip {
                    text: Translation.tr("Refresh")
                }
            }
        }

        // ---- Account status (errors / locked keyring) ----
        Repeater {
            model: Mail.accounts.filter(a => (root.accountFilter === "" || a.id === root.accountFilter) && ["locked", "error", "offline"].includes(Mail.statusByAccount[a.id]?.state))
            delegate: Rectangle {
                id: statusBox
                required property var modelData
                readonly property var st: Mail.statusByAccount[modelData.id]
                Layout.fillWidth: true
                radius: Appearance.rounding.small
                readonly property bool offline: st?.state === "offline"
                color: offline ? Appearance.colors.colLayer2 : Appearance.colors.colErrorContainer
                implicitHeight: statusRow.implicitHeight + 16
                RowLayout {
                    id: statusRow
                    anchors.fill: parent
                    anchors.margins: 8
                    spacing: 8
                    MaterialSymbol {
                        text: statusBox.st?.state === "locked" ? "lock" : statusBox.offline ? "cloud_off" : "error"
                        iconSize: Appearance.font.pixelSize.larger
                        color: statusBox.offline ? Appearance.colors.colSubtext : Appearance.colors.colOnErrorContainer
                    }
                    StyledText {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        color: statusBox.offline ? Appearance.colors.colSubtext : Appearance.colors.colOnErrorContainer
                        font.pixelSize: Appearance.font.pixelSize.small
                        text: statusBox.st?.state === "locked"
                            ? Translation.tr("%1: keyring locked or password missing — unlock KeePassXC").arg(statusBox.modelData.name ?? statusBox.modelData.user)
                            : `${statusBox.modelData.name ?? statusBox.modelData.user}: ${statusBox.st?.error ?? ""}`
                    }
                }
            }
        }

        // ---- Latest OTP banner (10 min) ----
        Rectangle {
            id: otpBanner
            property var otp: Mail.lastOtp
            property bool fresh: false
            Layout.fillWidth: true
            visible: otp !== null && fresh
            radius: Appearance.rounding.normal
            color: Appearance.colors.colPrimaryContainer
            implicitHeight: otpRow.implicitHeight + 20
            function update() {
                fresh = otp !== null && (Date.now() - otp.time) < 10 * 60 * 1000;
            }
            onOtpChanged: update()
            Timer {
                running: otpBanner.visible
                interval: 15000
                repeat: true
                onTriggered: otpBanner.update()
            }
            RowLayout {
                id: otpRow
                anchors.fill: parent
                anchors.margins: 10
                spacing: 10
                MaterialSymbol {
                    text: "password"
                    iconSize: 26
                    color: Appearance.colors.colOnPrimaryContainer
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 0
                    StyledText {
                        text: otpBanner.otp?.code ?? ""
                        font.pixelSize: Appearance.font.pixelSize.huge
                        font.family: Appearance.font.family.monospace
                        font.letterSpacing: 2
                        color: Appearance.colors.colOnPrimaryContainer
                    }
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: `${otpBanner.otp?.from ?? ""} · ${otpBanner.otp?.subject ?? ""}`
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colOnPrimaryContainer
                    }
                }
                IconToolbarButton {
                    Layout.fillHeight: false
                    implicitHeight: 34
                    text: "content_copy"
                    colText: Appearance.colors.colOnPrimaryContainer
                    onClicked: Mail.copyText(otpBanner.otp.code)
                }
                IconToolbarButton {
                    Layout.fillHeight: false
                    implicitHeight: 34
                    text: "close"
                    colText: Appearance.colors.colOnPrimaryContainer
                    onClicked: otpBanner.fresh = false
                }
            }
        }

        // ---- Message list ----
        StyledListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 4
            popin: false
            model: ScriptModel {
                values: root.messages
                objectProp: "key"
            }

            delegate: Rectangle {
                id: msg
                required property var modelData
                readonly property string key: `${modelData.account}:${modelData.uid}`
                readonly property bool expanded: root.expandedKey === key
                readonly property var body: Mail.bodies[key]
                width: list.width
                radius: Appearance.rounding.small
                color: expanded ? Appearance.colors.colLayer2 : (msgMouse.containsMouse ? Appearance.colors.colLayer1Hover : "transparent")
                implicitHeight: msgCol.implicitHeight + 16

                MouseArea {
                    id: msgMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                    cursorShape: Qt.PointingHandCursor
                    onClicked: mouse => {
                        if (mouse.button === Qt.MiddleButton) {
                            Mail.markSeen(msg.modelData.account, msg.modelData.uid, !msg.modelData.seen);
                            return;
                        }
                        if (msg.expanded) {
                            root.expandedKey = "";
                            return;
                        }
                        root.expandedKey = msg.key;
                        Mail.loadBody(msg.modelData.account, msg.modelData.uid);
                        if (!msg.modelData.seen)
                            Mail.markSeen(msg.modelData.account, msg.modelData.uid, true);
                    }
                }

                ColumnLayout {
                    id: msgCol
                    anchors {
                        left: parent.left
                        right: parent.right
                        top: parent.top
                        margins: 8
                    }
                    spacing: 2

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        Rectangle {
                            visible: !msg.modelData.seen
                            implicitWidth: 8
                            implicitHeight: 8
                            radius: 4
                            color: Appearance.colors.colPrimary
                        }
                        StyledText {
                            Layout.fillWidth: true
                            elide: Text.ElideRight
                            text: msg.modelData.from
                            font.weight: msg.modelData.seen ? Font.Normal : Font.DemiBold
                            color: Appearance.colors.colOnLayer1
                        }
                        StyledText {
                            visible: root.multiAccount && root.accountFilter === ""
                            text: Mail.accountName(msg.modelData.account)
                            font.pixelSize: Appearance.font.pixelSize.smallest
                            color: Appearance.colors.colSubtext
                        }
                        StyledText {
                            text: root.timeLabel(msg.modelData.date)
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: msg.modelData.seen ? Appearance.colors.colSubtext : Appearance.colors.colPrimary
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        elide: Text.ElideRight
                        text: msg.modelData.subject
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.weight: msg.modelData.seen ? Font.Normal : Font.Medium
                        color: Appearance.colors.colOnLayer1
                    }
                    StyledText {
                        Layout.fillWidth: true
                        visible: !msg.expanded && msg.modelData.preview.length > 0
                        text: msg.modelData.preview
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colSubtext
                    }

                    // ---- Expanded: body + actions ----
                    Loader {
                        Layout.fillWidth: true
                        Layout.topMargin: 6
                        active: msg.expanded
                        visible: active
                        sourceComponent: ColumnLayout {
                            spacing: 8

                            RowLayout {
                                Layout.fillWidth: true
                                visible: !!msg.body?.otp
                                spacing: 8
                                RippleButton {
                                    implicitHeight: 36
                                    implicitWidth: otpChip.implicitWidth + 24
                                    buttonRadius: Appearance.rounding.full
                                    colBackground: Appearance.colors.colPrimaryContainer
                                    onClicked: Mail.copyText(msg.body.otp)
                                    contentItem: RowLayout {
                                        id: otpChip
                                        anchors.centerIn: parent
                                        spacing: 6
                                        MaterialSymbol {
                                            text: "content_copy"
                                            iconSize: Appearance.font.pixelSize.normal
                                            color: Appearance.colors.colOnPrimaryContainer
                                        }
                                        StyledText {
                                            text: msg.body?.otp ?? ""
                                            font.family: Appearance.font.family.monospace
                                            font.pixelSize: Appearance.font.pixelSize.large
                                            color: Appearance.colors.colOnPrimaryContainer
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: Math.min(bodyText.implicitHeight + 16, 420)
                                radius: Appearance.rounding.small
                                color: Appearance.colors.colLayer1
                                StyledFlickable {
                                    id: bodyFlick
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    clip: true
                                    contentHeight: bodyText.implicitHeight
                                    TextEdit {
                                        id: bodyText
                                        width: bodyFlick.width
                                        readOnly: true
                                        selectByMouse: true
                                        wrapMode: TextEdit.Wrap
                                        textFormat: TextEdit.PlainText
                                        text: msg.body?.loading ? Translation.tr("Loading…") : (msg.body?.text || Translation.tr("(empty)"))
                                        color: Appearance.colors.colOnLayer1
                                        selectionColor: Appearance.colors.colPrimary
                                        selectedTextColor: Appearance.colors.colOnPrimary
                                        font.family: Appearance.font.family.main
                                        font.pixelSize: Appearance.font.pixelSize.small
                                    }
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: 2
                                Item { Layout.fillWidth: true }
                                IconToolbarButton {
                                    Layout.fillHeight: false
                                    implicitHeight: 34
                                    text: msg.modelData.seen ? "mark_email_unread" : "mark_email_read"
                                    onClicked: Mail.markSeen(msg.modelData.account, msg.modelData.uid, !msg.modelData.seen)
                                    StyledToolTip { text: msg.modelData.seen ? Translation.tr("Mark unread") : Translation.tr("Mark read") }
                                }
                                IconToolbarButton {
                                    Layout.fillHeight: false
                                    implicitHeight: 34
                                    text: "content_copy"
                                    onClicked: Mail.copyText(msg.body?.text ?? "")
                                    StyledToolTip { text: Translation.tr("Copy text") }
                                }
                                IconToolbarButton {
                                    Layout.fillHeight: false
                                    implicitHeight: 34
                                    text: "archive"
                                    onClicked: {
                                        root.expandedKey = "";
                                        Mail.archive(msg.modelData.account, msg.modelData.uid);
                                    }
                                    StyledToolTip { text: Translation.tr("Archive") }
                                }
                                IconToolbarButton {
                                    Layout.fillHeight: false
                                    implicitHeight: 34
                                    text: "delete"
                                    onClicked: {
                                        root.expandedKey = "";
                                        Mail.remove(msg.modelData.account, msg.modelData.uid);
                                    }
                                    StyledToolTip { text: Translation.tr("Delete") }
                                }
                            }
                        }
                    }
                }
            }
        }

        // Empty / loading state
        StyledText {
            Layout.alignment: Qt.AlignHCenter
            Layout.bottomMargin: 20
            visible: root.messages.length === 0
            text: Mail.accounts.length === 0
                ? Translation.tr("No accounts. Add them under mail.accounts in config.json")
                : (Object.values(Mail.statusByAccount).some(s => s.state === "connecting") ? Translation.tr("Connecting…") : Translation.tr("Inbox empty"))
            color: Appearance.colors.colSubtext
        }
    }
}

pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.services
import qs.modules.common
import qs.modules.common.widgets

/**
 * Mail settings: general options + IMAP account editor.
 * Passwords go to the Secret Service (KeePassXC): application=ii-mail account=<user>.
 */
ContentPage {
    id: page
    forceWidth: true

    readonly property var accounts: Config.options.mail.accounts ?? []

    function setAccounts(list) {
        Config.options.mail.accounts = list;
    }
    function updateAccount(i, changes) {
        const list = page.accounts.map(a => Object.assign({}, a));
        Object.assign(list[i], changes);
        setAccounts(list);
    }
    function removeAccount(i) {
        const list = page.accounts.slice();
        list.splice(i, 1);
        setAccounts(list);
    }
    function addAccount() {
        const list = page.accounts.map(a => Object.assign({}, a));
        let n = list.length + 1;
        while (list.some(a => a.id === `account${n}`)) n++;
        list.push({ id: `account${n}`, name: "", host: "", port: 993, user: "", folder: "INBOX" });
        setAccounts(list);
    }

    ContentSection {
        icon: "mail"
        title: Translation.tr("Mail")

        GroupedList {
            ConfigSwitch {
                buttonIcon: "inbox"
                text: Translation.tr("Enable Mail tab in the left sidebar")
                checked: Config.options.mail.enable
                onCheckedChanged: Config.options.mail.enable = checked
            }
            ConfigSwitch {
                buttonIcon: "password"
                text: Translation.tr("Auto-copy one-time codes from new mail")
                checked: Config.options.mail.otpAutoCopy
                onCheckedChanged: Config.options.mail.otpAutoCopy = checked
            }
            ConfigSwitch {
                buttonIcon: "notifications"
                text: Translation.tr("Notify on new mail")
                checked: Config.options.mail.notify
                onCheckedChanged: Config.options.mail.notify = checked
            }
            ConfigSpinBox {
                icon: "format_list_numbered"
                text: Translation.tr("Messages kept per account")
                value: Config.options.mail.fetchCount
                from: 10
                to: 200
                stepSize: 10
                onValueChanged: Config.options.mail.fetchCount = value
            }
        }
    }

    ContentSection {
        icon: "alternate_email"
        title: Translation.tr("Accounts")

        StyledText {
            Layout.fillWidth: true
            visible: page.accounts.length === 0
            text: Translation.tr("No accounts yet.")
            color: Appearance.colors.colSubtext
        }

        Repeater {
            model: page.accounts.length
            delegate: AccountCard {}
        }

        RippleButtonWithIcon {
            materialIcon: "add"
            mainText: Translation.tr("Add account")
            onClicked: page.addAccount()
        }
    }

    component Field: ColumnLayout {
        id: field
        property string label
        property alias text: tf.text
        property alias placeholderText: tf.placeholderText
        property alias echoMode: tf.echoMode
        property alias inputMethodHints: tf.inputMethodHints
        signal committed(string value)
        Layout.fillWidth: true
        spacing: 2
        MaterialTextField {
            id: tf
            Layout.fillWidth: true
            placeholderText: field.label
            onEditingFinished: field.committed(text)
        }
    }

    component AccountCard: Rectangle {
        id: card
        required property int index
        readonly property var acc: page.accounts[index] ?? ({})
        property string testState: "" // "", "testing", "ok", "error"
        property string testMessage: ""

        Layout.fillWidth: true
        radius: Appearance.rounding.normal
        color: Appearance.colors.colLayer1
        implicitHeight: cardCol.implicitHeight + 32

        function test(password) {
            card.testState = "testing";
            card.testMessage = "";
            testProc.pw = password;
            testProc.running = false;
            testProc.running = true;
        }

        Process {
            id: testProc
            property string pw: ""
            stdinEnabled: true
            command: ["python3", Quickshell.shellPath("scripts/mail/mailtest.py"), JSON.stringify(card.acc)]
            onStarted: {
                write(pw);
                stdinEnabled = false; // close stdin -> EOF
            }
            onExited: stdinEnabled = true
            stdout: SplitParser {
                onRead: line => {
                    if (line.startsWith("ok ")) {
                        const [, unread, total] = line.split(" ");
                        card.testState = "ok";
                        card.testMessage = Translation.tr("Connected · %1 unread of %2").arg(unread).arg(total);
                    } else {
                        card.testState = "error";
                        card.testMessage = line.replace(/^error /, "");
                    }
                }
            }
        }

        Process {
            id: storeProc
            property string pw: ""
            property string user: ""
            stdinEnabled: true
            command: ["secret-tool", "store", `--label=Mail: ${user}`, "application", "ii-mail", "account", user]
            onStarted: {
                write(pw);
                stdinEnabled = false;
            }
            onExited: (code, status) => {
                stdinEnabled = true;
                if (code === 0) {
                    passwordField.text = "";
                    card.test("");
                } else {
                    card.testState = "error";
                    card.testMessage = Translation.tr("Could not save the password (is KeePassXC unlocked?)");
                }
            }
        }

        ColumnLayout {
            id: cardCol
            anchors {
                left: parent.left
                right: parent.right
                top: parent.top
                margins: 16
            }
            spacing: 10

            RowLayout {
                Layout.fillWidth: true
                spacing: 8
                MaterialSymbol {
                    text: "account_circle"
                    iconSize: 26
                    color: Appearance.colors.colOnLayer1
                }
                StyledText {
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                    text: card.acc.name || card.acc.user || Translation.tr("New account")
                    font.pixelSize: Appearance.font.pixelSize.large
                    color: Appearance.colors.colOnLayer1
                }
                RippleButtonWithIcon {
                    materialIcon: "delete"
                    mainText: Translation.tr("Remove")
                    onClicked: page.removeAccount(card.index)
                }
            }

            GridLayout {
                Layout.fillWidth: true
                columns: 2
                columnSpacing: 8
                rowSpacing: 8

                Field {
                    label: Translation.tr("Display name")
                    text: card.acc.name ?? ""
                    onCommitted: v => page.updateAccount(card.index, { name: v.trim() })
                }
                Field {
                    label: Translation.tr("Email / username")
                    text: card.acc.user ?? ""
                    inputMethodHints: Qt.ImhEmailCharactersOnly | Qt.ImhNoAutoUppercase
                    onCommitted: v => {
                        const user = v.trim();
                        const changes = { user: user };
                        // Guess the server from the address the first time
                        if (!card.acc.host && user.includes("@"))
                            changes.host = `mail.${user.split("@")[1]}`;
                        page.updateAccount(card.index, changes);
                    }
                }
                Field {
                    label: Translation.tr("IMAP server")
                    text: card.acc.host ?? ""
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhUrlCharactersOnly
                    onCommitted: v => page.updateAccount(card.index, { host: v.trim() })
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8
                    Field {
                        Layout.preferredWidth: 90
                        Layout.fillWidth: false
                        label: Translation.tr("Port")
                        text: `${card.acc.port ?? 993}`
                        inputMethodHints: Qt.ImhDigitsOnly
                        onCommitted: v => page.updateAccount(card.index, { port: parseInt(v) || 993 })
                    }
                    Field {
                        label: Translation.tr("Folder")
                        text: card.acc.folder ?? "INBOX"
                        onCommitted: v => page.updateAccount(card.index, { folder: v.trim() || "INBOX" })
                    }
                }
                Field {
                    id: passwordField
                    Layout.columnSpan: 2
                    label: Translation.tr("Password (saved to keyring; leave empty to keep the stored one)")
                    echoMode: TextInput.Password
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: 8

                RippleButtonWithIcon {
                    materialIcon: "save"
                    mainText: Translation.tr("Save password")
                    enabled: passwordField.text.length > 0 && (card.acc.user ?? "").length > 0
                    opacity: enabled ? 1 : 0.5
                    onClicked: {
                        storeProc.user = card.acc.user;
                        storeProc.pw = passwordField.text;
                        storeProc.running = true;
                    }
                }
                RippleButtonWithIcon {
                    materialIcon: "network_check"
                    mainText: Translation.tr("Test")
                    enabled: (card.acc.user ?? "").length > 0 && (card.acc.host ?? "").length > 0 && card.testState !== "testing"
                    opacity: enabled ? 1 : 0.5
                    onClicked: card.test(passwordField.text)
                }
                MaterialSymbol {
                    visible: card.testState !== ""
                    text: card.testState === "ok" ? "check_circle" : card.testState === "error" ? "error" : "hourglass_top"
                    iconSize: Appearance.font.pixelSize.larger
                    color: card.testState === "error" ? Appearance.colors.colError : card.testState === "ok" ? Appearance.colors.colPrimary : Appearance.colors.colSubtext
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: card.testState === "testing" ? Translation.tr("Connecting…") : card.testMessage
                    color: card.testState === "error" ? Appearance.colors.colError : Appearance.colors.colOnLayer1
                    font.pixelSize: Appearance.font.pixelSize.small
                }
            }
        }
    }
}

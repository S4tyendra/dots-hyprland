pragma ComponentBehavior: Bound
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.common.functions
import Qt5Compat.GraphicalEffects
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Hyprland
import Quickshell.Wayland
import Quickshell.Widgets

/**
 * Android-style recents switcher (Super+Tab).
 *  - Super+Tab, release Super -> switch to the selected window (Alt+Tab style, MRU order)
 *  - Keep holding Super: Tab / Shift+Tab / arrows / wheel to browse, swipe a card up or Del to close it
 *  - quickshell:recentsToggle (unbound) opens it sticky: stays until Enter/click or Esc
 *  - M: all monitors <-> this monitor, W: all workspaces <-> this workspace
 */
Scope {
    id: root

    property bool open: false
    property var entries: []
    property int index: 0
    property var screenForOpen: null

    // Hold/tap tracking
    property bool sticky: false // opened via recentsToggle: stays until Enter/Esc
    onOpenChanged: if (!open) sticky = false

    readonly property bool allMonitors: Config.options.recents.allMonitors
    readonly property bool currentWorkspaceOnly: Config.options.recents.currentWorkspaceOnly

    function focusedMonitorData() {
        return HyprlandData.monitors.find(m => m.focused) ?? HyprlandData.monitors[0];
    }

    function rebuild(keepAddress) {
        const mon = focusedMonitorData();
        let list = HyprlandData.windowList.filter(w => w.mapped !== false && !w.hidden && w.workspace?.id !== undefined);
        if (!root.allMonitors && mon)
            list = list.filter(w => w.monitor === mon.id);
        if (root.currentWorkspaceOnly && mon)
            list = list.filter(w => w.workspace.id === mon.activeWorkspace?.id || w.workspace.id === mon.specialWorkspace?.id);
        list.sort((a, b) => a.focusHistoryID - b.focusHistoryID);
        root.entries = list;
        if (keepAddress) {
            const i = list.findIndex(w => w.address === keepAddress);
            root.index = i >= 0 ? i : Math.min(root.index, Math.max(0, list.length - 1));
        }
    }

    function show(direction) {
        const mon = focusedMonitorData();
        root.screenForOpen = Quickshell.screens.find(s => s.name === mon?.name) ?? Quickshell.screens[0];
        rebuild();
        if (root.entries.length === 0) {
            root.index = 0;
        } else if (direction > 0) {
            root.index = root.entries.length > 1 ? 1 : 0;
        } else {
            root.index = root.entries.length - 1;
        }
        root.open = true;
    }

    function step(delta) {
        if (root.entries.length === 0)
            return;
        root.index = (root.index + delta + root.entries.length) % root.entries.length;
    }

    function onShortcut(direction) {
        if (!root.open) {
            show(direction);
            // Super already released (very fast tap): behave like Alt+Tab -> previous window
            if (!GlobalStates.superDown && !root.sticky)
                commit();
            return;
        }
        step(direction);
    }

    function commit() {
        if (!root.open)
            return;
        const w = root.entries[root.index];
        root.open = false;
        if (w)
            Hyprland.dispatch(`hl.dsp.focus({ window = "address:${w.address}" })`);
    }

    function cancel() {
        root.open = false;
    }

    function closeWindow(i) {
        const w = root.entries[i];
        if (!w)
            return;
        Hyprland.dispatch(`hl.dsp.window.close({ window = "address:${w.address}" })`);
        const list = root.entries.slice();
        list.splice(i, 1);
        root.entries = list;
        if (root.index >= list.length)
            root.index = Math.max(0, list.length - 1);
        if (list.length === 0)
            root.cancel();
    }

    function toggleMonitors() {
        const keep = root.entries[root.index]?.address;
        Config.options.recents.allMonitors = !Config.options.recents.allMonitors;
        rebuild(keep);
    }

    function toggleWorkspace() {
        const keep = root.entries[root.index]?.address;
        Config.options.recents.currentWorkspaceOnly = !Config.options.recents.currentWorkspaceOnly;
        rebuild(keep);
    }

    function toplevelFor(address) {
        return ToplevelManager.toplevels.values.find(t => `0x${t.HyprlandToplevel?.address}` === address) ?? null;
    }

    Connections {
        target: GlobalStates
        function onSuperDownChanged() {
            // Released Super: switch to the selected window (Alt+Tab style)
            if (!GlobalStates.superDown && root.open && !root.sticky)
                root.commit();
        }
    }

    PanelWindow {
        id: panelWindow
        visible: root.open
        screen: root.screenForOpen
        color: "transparent"

        WlrLayershell.namespace: "quickshell:recents"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.keyboardFocus: root.open ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Ignore

        anchors {
            top: true
            bottom: true
            left: true
            right: true
        }

        Item {
            id: content
            anchors.fill: parent
            focus: root.open

            Keys.onPressed: event => {
                const shift = event.modifiers & Qt.ShiftModifier;
                switch (event.key) {
                case Qt.Key_Escape:
                    root.cancel();
                    break;
                case Qt.Key_Return:
                case Qt.Key_Enter:
                case Qt.Key_Space:
                    root.commit();
                    break;
                case Qt.Key_Tab:
                    root.step(shift ? -1 : 1);
                    break;
                case Qt.Key_Backtab:
                case Qt.Key_Left:
                case Qt.Key_H:
                case Qt.Key_A:
                    root.step(-1);
                    break;
                case Qt.Key_Right:
                case Qt.Key_L:
                case Qt.Key_D:
                    root.step(1);
                    break;
                case Qt.Key_Home:
                    root.index = 0;
                    break;
                case Qt.Key_End:
                    root.index = Math.max(0, root.entries.length - 1);
                    break;
                case Qt.Key_Delete:
                case Qt.Key_X:
                case Qt.Key_Q:
                case Qt.Key_Up:
                    root.closeWindow(root.index);
                    break;
                case Qt.Key_M:
                    root.toggleMonitors();
                    break;
                case Qt.Key_W:
                    root.toggleWorkspace();
                    break;
                default:
                    if (event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
                        const i = event.key - Qt.Key_1;
                        if (i < root.entries.length) {
                            root.index = i;
                            root.commit();
                        }
                    } else {
                        return;
                    }
                }
                event.accepted = true;
            }

            // Scrim; compositor blur comes from the layer rule
            Rectangle {
                anchors.fill: parent
                color: ColorUtils.transparentize(Appearance.m3colors.m3background, 0.35)
                MouseArea {
                    anchors.fill: parent
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    onClicked: root.cancel()
                    onWheel: wheel => root.step(wheel.angleDelta.y > 0 || wheel.angleDelta.x > 0 ? -1 : 1)
                }
            }

            // Top: scope chips
            RowLayout {
                id: chips
                anchors {
                    top: parent.top
                    horizontalCenter: parent.horizontalCenter
                    topMargin: parent.height * 0.08
                }
                spacing: 8

                component Chip: RippleButton {
                    id: chip
                    property string chipIcon
                    property string label
                    property string hint
                    implicitHeight: 40
                    implicitWidth: chipRow.implicitWidth + 32
                    buttonRadius: Appearance.rounding.full
                    colBackground: Appearance.colors.colLayer1
                    colBackgroundToggled: Appearance.colors.colSecondaryContainer
                    colBackgroundToggledHover: Appearance.colors.colSecondaryContainerHover
                    contentItem: RowLayout {
                        id: chipRow
                        spacing: 8
                        anchors.centerIn: parent
                        MaterialSymbol {
                            text: chip.chipIcon
                            iconSize: Appearance.font.pixelSize.larger
                            fill: chip.toggled ? 1 : 0
                            color: chip.toggled ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                        }
                        StyledText {
                            text: chip.label
                            color: chip.toggled ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer1
                        }
                        StyledText {
                            text: chip.hint
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: Appearance.colors.colSubtext
                        }
                    }
                }

                Chip {
                    chipIcon: "desktop_windows"
                    label: root.allMonitors ? Translation.tr("All monitors") : Translation.tr("This monitor")
                    hint: "M"
                    toggled: !root.allMonitors
                    onClicked: root.toggleMonitors()
                }
                Chip {
                    chipIcon: "tab"
                    label: root.currentWorkspaceOnly ? Translation.tr("This workspace") : Translation.tr("All workspaces")
                    hint: "W"
                    toggled: root.currentWorkspaceOnly
                    onClicked: root.toggleWorkspace()
                }
            }

            StyledText {
                anchors.centerIn: parent
                visible: root.entries.length === 0
                text: Translation.tr("No recent windows")
                font.pixelSize: Appearance.font.pixelSize.huge
                color: Appearance.colors.colSubtext
            }

            // Card carousel
            ListView {
                id: carousel
                readonly property real cardHeight: panelWindow.height * 0.55
                readonly property real cardWidth: Math.min(panelWindow.width * 0.5, cardHeight * (panelWindow.width / Math.max(1, panelWindow.height)))
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    verticalCenterOffset: 30
                }
                height: cardHeight + 120
                orientation: ListView.Horizontal
                spacing: 28
                clip: false
                interactive: true
                boundsBehavior: Flickable.StopAtBounds
                highlightRangeMode: ListView.StrictlyEnforceRange
                preferredHighlightBegin: (width - cardWidth) / 2
                preferredHighlightEnd: (width + cardWidth) / 2
                highlightMoveDuration: 220
                currentIndex: root.index
                onCurrentIndexChanged: if (currentIndex !== root.index && currentIndex >= 0) root.index = currentIndex
                model: root.entries

                delegate: Item {
                    id: card
                    required property var modelData
                    required property int index
                    readonly property bool selected: ListView.isCurrentItem
                    readonly property var toplevel: root.open ? root.toplevelFor(modelData.address) : null
                    readonly property real winAspect: (modelData.size?.[0] ?? 16) / Math.max(1, modelData.size?.[1] ?? 9)
                    width: carousel.cardWidth
                    height: carousel.height
                    scale: selected ? 1 : 0.88
                    opacity: selected ? 1 : 0.72
                    Behavior on scale { animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this) }
                    Behavior on opacity { animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this) }

                    // Header: icon + title + location
                    RowLayout {
                        id: header
                        anchors {
                            left: cardBody.left
                            right: cardBody.right
                            bottom: cardBody.top
                            bottomMargin: 10
                        }
                        opacity: 1 + cardBody.y / (carousel.cardHeight * 0.5)
                        spacing: 10
                        IconImage {
                            implicitSize: 28
                            source: Quickshell.iconPath(AppSearch.guessIcon(card.modelData.class), "image-missing")
                        }
                        StyledText {
                            Layout.fillWidth: true
                            text: card.modelData.title || card.modelData.class
                            elide: Text.ElideRight
                            font.pixelSize: Appearance.font.pixelSize.normal
                            color: Appearance.colors.colOnLayer0
                        }
                        Rectangle {
                            radius: Appearance.rounding.full
                            color: Appearance.colors.colLayer1
                            implicitHeight: locText.implicitHeight + 6
                            implicitWidth: locText.implicitWidth + 14
                            StyledText {
                                id: locText
                                anchors.centerIn: parent
                                text: {
                                    const ws = card.modelData.workspace?.name ?? "";
                                    const mon = HyprlandData.monitors.find(m => m.id === card.modelData.monitor)?.name ?? "";
                                    return root.allMonitors && HyprlandData.monitors.length > 1 ? `${ws} · ${mon}` : ws;
                                }
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colSubtext
                            }
                        }
                    }

                    // Card (draggable up to dismiss)
                    Item {
                        id: cardBody
                        width: parent.width
                        height: carousel.cardHeight
                        y: restY
                        readonly property real restY: (parent.height - height) / 2 + 20
                        opacity: Math.max(0, 1 + (y - restY) / (height * 0.9))

                        Behavior on y {
                            enabled: !dragArea.drag.active
                            animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this)
                        }

                        StyledRectangularShadow {
                            target: cardFrame
                        }
                        Rectangle {
                            id: cardFrame
                            anchors.fill: parent
                            radius: Appearance.rounding.windowRounding + 6
                            color: Appearance.colors.colLayer1
                            border.width: card.selected ? 2 : 0
                            border.color: Appearance.colors.colPrimary

                            Item {
                                id: previewHolder
                                anchors.fill: parent
                                anchors.margins: card.selected ? 2 : 0
                                layer.enabled: true
                                layer.effect: OpacityMask {
                                    maskSource: Rectangle {
                                        width: previewHolder.width
                                        height: previewHolder.height
                                        radius: cardFrame.radius - 2
                                    }
                                }

                                ScreencopyView {
                                    id: preview
                                    anchors.centerIn: parent
                                    // Fit window aspect inside the card
                                    readonly property real holderAspect: previewHolder.width / Math.max(1, previewHolder.height)
                                    width: card.winAspect > holderAspect ? previewHolder.width : previewHolder.height * card.winAspect
                                    height: card.winAspect > holderAspect ? previewHolder.width / card.winAspect : previewHolder.height
                                    captureSource: card.toplevel
                                    live: card.selected || Config.options.recents.livePreview
                                }

                                IconImage {
                                    anchors.centerIn: parent
                                    visible: !preview.hasContent
                                    implicitSize: Math.min(parent.width, parent.height) * 0.3
                                    source: Quickshell.iconPath(AppSearch.guessIcon(card.modelData.class), "image-missing")
                                }
                            }
                        }

                        MouseArea {
                            id: dragArea
                            anchors.fill: parent
                            acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                            cursorShape: Qt.PointingHandCursor
                            drag.target: cardBody
                            drag.axis: Drag.YAxis
                            drag.minimumY: -cardBody.height * 1.5
                            drag.maximumY: cardBody.restY
                            drag.filterChildren: true
                            property real pressY: 0
                            onPressed: mouse => pressY = mouse.y
                            onReleased: mouse => {
                                if (cardBody.restY - cardBody.y > cardBody.height * 0.3) {
                                    root.closeWindow(card.index);
                                } else {
                                    cardBody.y = cardBody.restY;
                                }
                            }
                            onClicked: mouse => {
                                if (Math.abs(mouse.y - pressY) > 8)
                                    return;
                                if (mouse.button === Qt.MiddleButton) {
                                    root.closeWindow(card.index);
                                    return;
                                }
                                root.index = card.index;
                                root.commit();
                            }
                        }
                    }

                    // Close button under the selected card
                    RippleButton {
                        anchors {
                            top: cardBody.bottom
                            topMargin: 14
                            horizontalCenter: cardBody.horizontalCenter
                        }
                        visible: card.selected
                        implicitWidth: 40
                        implicitHeight: 40
                        buttonRadius: Appearance.rounding.full
                        colBackground: Appearance.colors.colLayer1
                        onClicked: root.closeWindow(card.index)
                        contentItem: MaterialSymbol {
                            anchors.centerIn: parent
                            text: "close"
                            iconSize: Appearance.font.pixelSize.larger
                            color: Appearance.colors.colOnLayer1
                        }
                    }
                }
            }

            // Bottom hints
            StyledText {
                anchors {
                    bottom: parent.bottom
                    horizontalCenter: parent.horizontalCenter
                    bottomMargin: parent.height * 0.05
                }
                text: Translation.tr("Tab / ←→ browse · Enter switch · swipe up / Del close · M monitors · W workspaces · Esc cancel")
                font.pixelSize: Appearance.font.pixelSize.small
                color: Appearance.colors.colSubtext
            }
        }
    }

    GlobalShortcut {
        name: "recentsToggle"
        description: "Recents: open and keep open (no switch on Super release)"
        onPressed: {
            if (root.open) { root.cancel(); return; }
            root.sticky = true;
            root.show(1);
        }
    }
    GlobalShortcut {
        name: "recentsNext"
        description: "Recents: open / next window (MRU)"
        onPressed: root.onShortcut(1)
    }
    GlobalShortcut {
        name: "recentsPrev"
        description: "Recents: open / previous window (MRU)"
        onPressed: root.onShortcut(-1)
    }
    GlobalShortcut {
        name: "recentsToggleMonitors"
        description: "Recents: toggle all monitors / current monitor"
        onPressed: if (root.open) root.toggleMonitors()
    }
    GlobalShortcut {
        name: "recentsToggleWorkspace"
        description: "Recents: toggle all workspaces / current workspace"
        onPressed: if (root.open) root.toggleWorkspace()
    }
}

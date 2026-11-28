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

/**
 * Drop shelf. A thin invisible strip sits on the screen edge (a small handle shows when the shelf has items).
 *  - Drag anything onto the edge: the shelf slides out. Drop files, folders, links, images or text.
 *    Shift-drag (move) or the "keep copies" toggle stores a copy instead of referencing the original.
 *  - Drag items back out into any app. Click to select several, then drag one of them to drag all.
 *  - Double-click opens, right-click for actions. Super+Shift+V or a click on the handle pins it open.
 */
Scope {
    id: root

    // Edge per monitor. "auto": an outer edge the pointer can't slide past into another monitor
    // (right, else left, else bottom, else top). Otherwise the configured edge on every monitor.
    function edgeFor(scr) {
        const pref = Config.options.shelf.edge;
        if (pref !== "auto" && pref !== "")
            return pref;
        const others = Quickshell.screens.filter(o => o.name !== scr.name);
        const vOverlap = o => o.y < scr.y + scr.height && o.y + o.height > scr.y;
        const hOverlap = o => o.x < scr.x + scr.width && o.x + o.width > scr.x;
        const blocked = {
            right: others.some(o => vOverlap(o) && Math.abs(o.x - (scr.x + scr.width)) <= 2),
            left: others.some(o => vOverlap(o) && Math.abs(o.x + o.width - scr.x) <= 2),
            bottom: others.some(o => hOverlap(o) && Math.abs(o.y - (scr.y + scr.height)) <= 2),
            top: others.some(o => hOverlap(o) && Math.abs(o.y + o.height - scr.y) <= 2)
        };
        return ["right", "left", "bottom", "top"].find(e => !blocked[e]) ?? "right";
    }
    property string pinnedScreen: ""

    Connections {
        target: Shelf
        function onOpenChanged() {
            if (Shelf.open) {
                root.pinnedScreen = (HyprlandData.monitors.find(m => m.focused) ?? HyprlandData.monitors[0])?.name ?? "";
                Shelf.refreshMissing();
            }
        }
    }

    GlobalShortcut {
        name: "shelfToggle"
        description: "Toggles the drop shelf"
        onPressed: Shelf.open = !Shelf.open
    }

    Variants {
        model: Config.options.shelf.enable ? Quickshell.screens : []

        PanelWindow {
            id: win
            required property var modelData
            screen: modelData

            readonly property string edge: root.edgeFor(modelData)
            readonly property bool horizontal: edge === "top" || edge === "bottom"
            readonly property real stripThickness: Shelf.items.length > 0 ? 10 : 4
            readonly property bool pinned: Shelf.open && root.pinnedScreen === modelData.name
            readonly property bool dragOver: dropArea.containsDrag
            property bool draggingOut: false
            property bool hold: false // stays out after a drop/hover until the pointer leaves for a moment
            property string menuPath: ""
            readonly property bool expanded: pinned || dragOver || draggingOut || hold || menuPath !== ""
            readonly property bool dropKeepsCopy: dragOver && (dropArea.drag.action === Qt.MoveAction || Config.options.shelf.copyOnDrop)

            onDragOverChanged: {
                if (dragOver) {
                    hold = true;
                    holdTimer.stop();
                } else {
                    holdTimer.restart();
                }
            }
            // Dragged out of the shelf: close shortly after the drop
            onDraggingOutChanged: if (!draggingOut) autoCloseTimer.restart()
            onPinnedChanged: {
                if (pinned && !panelHover.hovered) leaveTimer.restart();
                else if (!pinned) leaveTimer.stop();
            }

            function closeNow() {
                if (win.pinned) Shelf.open = false;
                win.hold = false;
                win.menuPath = "";
                leaveTimer.stop();
            }

            // After a drop in or a drag out: close regardless of where the pointer is
            Timer {
                id: autoCloseTimer
                interval: 600
                onTriggered: if (!win.dragOver && !win.draggingOut) win.closeNow()
            }
            // Opened manually: close 5s after the pointer leaves (or 5s after opening if it never enters)
            Timer {
                id: leaveTimer
                interval: 5000
                onTriggered: if (win.pinned && !panelHover.hovered && win.menuPath === "") win.closeNow()
            }
            onExpandedChanged: if (!expanded) menuPath = ""

            Timer {
                id: holdTimer
                interval: 900
                onTriggered: if (!panelHover.hovered && !win.draggingOut) win.hold = false
            }

            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "quickshell:shelf"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: win.pinned ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

            // Full-screen surface; the input mask keeps everything but the strip/panel click-through
            anchors {
                top: true
                bottom: true
                left: true
                right: true
            }

            mask: Region {
                item: win.expanded ? expandedHit : stripHit
            }

            // Input regions
            Item {
                id: stripHit
                // Most of the edge, leaving the corners alone
                width: win.horizontal ? win.width * 0.6 : win.stripThickness
                height: win.horizontal ? win.stripThickness : win.height * 0.8
                x: win.horizontal ? (win.width - width) / 2 : (win.edge === "left" ? 0 : win.width - width)
                y: win.horizontal ? (win.edge === "top" ? 0 : win.height - height) : (win.height - height) / 2
            }
            Item {
                id: expandedHit
                // Union of the strip and the panel stretched out to the edge
                readonly property real px1: win.edge === "left" ? 0 : panel.x
                readonly property real px2: win.edge === "right" ? win.width : panel.x + panel.width
                readonly property real py1: win.edge === "top" ? 0 : panel.y
                readonly property real py2: win.edge === "bottom" ? win.height : panel.y + panel.height
                x: Math.min(px1, stripHit.x)
                y: Math.min(py1, stripHit.y)
                width: Math.max(px2, stripHit.x + stripHit.width) - x
                height: Math.max(py2, stripHit.y + stripHit.height) - y
            }

            DropArea {
                id: dropArea
                anchors.fill: parent
                onEntered: drag => {
                    if (drag.source) { // our own item being dragged around
                        drag.accepted = false;
                        return;
                    }
                    drag.accept(Qt.CopyAction);
                }
                onDropped: drop => {
                    if (drop.source)
                        return;
                    const copy = drop.proposedAction === Qt.MoveAction;
                    const imageFormat = drop.formats.find(f => f.startsWith("image/"));
                    if (drop.hasUrls && drop.urls.length > 0) {
                        Shelf.addUrls(drop.urls, copy);
                    } else if (imageFormat) {
                        Shelf.addImageData(drop.getDataAsArrayBuffer(imageFormat), imageFormat.split("/")[1].replace("jpeg", "jpg").replace(/\+.*/, ""));
                    } else if (drop.hasText) {
                        const t = drop.text.trim();
                        if (/^https?:\/\/\S+$/.test(t))
                            Shelf.addUrls([t], copy);
                        else
                            Shelf.addText(drop.text);
                    }
                    drop.accept(Qt.CopyAction);
                    win.hold = true;
                    autoCloseTimer.restart();
                }
            }

            // Handle shown while collapsed and the shelf has items
            Rectangle {
                id: handle
                visible: !win.expanded && Shelf.items.length > 0
                property real thick: handleHover.hovered ? 8 : 5
                width: win.horizontal ? 64 : thick
                height: win.horizontal ? thick : 64
                radius: thick / 2
                x: win.horizontal ? (win.width - width) / 2 : (win.edge === "left" ? 2 : win.width - width - 2)
                y: win.horizontal ? (win.edge === "top" ? 2 : win.height - height - 2) : (win.height - height) / 2
                color: Appearance.colors.colPrimary
                opacity: handleHover.hovered ? 1 : 0.65
                Behavior on thick { NumberAnimation { duration: 120 } }

                HoverHandler {
                    id: handleHover
                }
                TapHandler {
                    onTapped: Shelf.open = true
                }
            }
            StyledToolTip {
                visible: handleHover.hovered && handle.visible
                text: Translation.tr("Shelf · %1 item(s)").arg(Shelf.items.length)
            }

            // ---------------- Panel ----------------
            Rectangle {
                id: panel
                width: 360
                height: Math.min(win.height * (win.horizontal ? 0.6 : 0.8), Math.max(360, panelCol.implicitHeight + 24))
                x: win.horizontal ? (win.width - width) / 2
                    : win.edge === "left" ? (win.expanded ? 10 : -width - 20)
                    : (win.expanded ? win.width - width - 10 : win.width + 20)
                y: !win.horizontal ? (win.height - height) / 2
                    : win.edge === "top" ? (win.expanded ? 10 : -height - 20)
                    : (win.expanded ? win.height - height - 10 : win.height + 20)
                opacity: win.expanded ? 1 : 0
                visible: opacity > 0
                Behavior on x { animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this) }
                Behavior on y { animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this) }
                Behavior on opacity { animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this) }

                radius: Appearance.rounding.windowRounding
                color: Appearance.colors.colLayer0
                border.width: 1
                border.color: win.dragOver ? Appearance.colors.colPrimary : Appearance.colors.colLayer0Border

                HoverHandler {
                    id: panelHover
                    onHoveredChanged: {
                        if (hovered) {
                            if (win.expanded && !autoCloseTimer.running) win.hold = true;
                            holdTimer.stop();
                            leaveTimer.stop();
                        } else {
                            holdTimer.restart();
                            if (win.pinned) leaveTimer.restart();
                        }
                    }
                }

                focus: win.pinned
                Keys.onPressed: event => {
                    if (event.key === Qt.Key_Escape) {
                        if (win.menuPath !== "") win.menuPath = "";
                        else if (Shelf.selectedCount > 0) Shelf.clearSelection();
                        else win.closeNow();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_A && (event.modifiers & Qt.ControlModifier)) {
                        Shelf.selectAll();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Delete && Shelf.selectedCount > 0) {
                        Shelf.removePaths(Object.keys(Shelf.selected));
                        event.accepted = true;
                    } else if (event.key === Qt.Key_C && (event.modifiers & Qt.ControlModifier) && Shelf.selectedCount > 0) {
                        Shelf.copyFiles(Object.keys(Shelf.selected));
                        event.accepted = true;
                    }
                }

                ColumnLayout {
                    id: panelCol
                    anchors.fill: parent
                    anchors.margins: 12
                    spacing: 8

                    // Header
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 4
                        MaterialSymbol {
                            Layout.leftMargin: 4
                            text: "shelf_position"
                            iconSize: 22
                            color: Appearance.colors.colOnLayer0
                        }
                        StyledText {
                            Layout.fillWidth: true
                            Layout.leftMargin: 4
                            text: Shelf.items.length > 0 ? Translation.tr("Shelf · %1").arg(Shelf.items.length) : Translation.tr("Shelf")
                            font.pixelSize: Appearance.font.pixelSize.large
                            color: Appearance.colors.colOnLayer0
                        }
                        MaterialLoadingIndicator {
                            visible: Shelf.busy
                            implicitSize: 22
                            loading: Shelf.busy
                        }
                        HeaderButton {
                            text: "file_copy"
                            toggled: Config.options.shelf.copyOnDrop
                            tip: Config.options.shelf.copyOnDrop ? Translation.tr("Keeping copies of dropped files (click to reference originals)") : Translation.tr("Referencing original files (click to always keep copies)")
                            onClicked: Config.options.shelf.copyOnDrop = !Config.options.shelf.copyOnDrop
                        }
                        HeaderButton {
                            text: Shelf.selectedCount > 0 && Shelf.selectedCount === Shelf.items.length ? "deselect" : "select_all"
                            enabled: Shelf.items.length > 0
                            tip: Translation.tr("Select all / none")
                            onClicked: Shelf.selectedCount === Shelf.items.length ? Shelf.clearSelection() : Shelf.selectAll()
                        }
                        HeaderButton {
                            text: "delete_sweep"
                            enabled: Shelf.items.length > 0
                            tip: Translation.tr("Clear shelf")
                            onClicked: Shelf.clear()
                        }
                        HeaderButton {
                            text: win.pinned ? "close" : "push_pin"
                            tip: win.pinned ? Translation.tr("Close (Super+Shift+V)") : Translation.tr("Keep open (Super+Shift+V)")
                            onClicked: {
                                if (win.pinned) {
                                    Shelf.open = false;
                                    win.hold = false;
                                } else {
                                    Shelf.open = true;
                                }
                            }
                        }
                    }

                    // Error line
                    StyledText {
                        Layout.fillWidth: true
                        visible: Shelf.lastError.length > 0
                        text: Shelf.lastError
                        wrapMode: Text.Wrap
                        maximumLineCount: 3
                        elide: Text.ElideRight
                        color: Appearance.colors.colError
                        font.pixelSize: Appearance.font.pixelSize.smaller
                    }

                    // Items / drop zone
                    Item {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.minimumHeight: 120
                        implicitHeight: Math.max(240, grid.contentHeight)

                        GridView {
                            id: grid
                            anchors.fill: parent
                            clip: true
                            cellWidth: Math.floor(width / 3)
                            cellHeight: 124
                            boundsBehavior: Flickable.StopAtBounds
                            interactive: contentHeight > height
                            model: ScriptModel {
                                values: Shelf.items
                                objectProp: "path"
                            }
                            delegate: ShelfTile {}
                        }

                        // Empty state / drop hint
                        Rectangle {
                            anchors.fill: parent
                            visible: Shelf.items.length === 0 || win.dragOver
                            radius: Appearance.rounding.normal
                            color: win.dragOver ? ColorUtils.transparentize(Appearance.colors.colPrimaryContainer, 0.15) : "transparent"
                            border.width: 2
                            border.color: win.dragOver ? Appearance.colors.colPrimary : Appearance.colors.colOutlineVariant

                            ColumnLayout {
                                anchors.centerIn: parent
                                spacing: 6
                                MaterialSymbol {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: win.dragOver ? (win.dropKeepsCopy ? "file_copy" : "download") : "move_to_inbox"
                                    iconSize: 44
                                    color: win.dragOver ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colSubtext
                                }
                                StyledText {
                                    Layout.alignment: Qt.AlignHCenter
                                    horizontalAlignment: Text.AlignHCenter
                                    text: win.dragOver ? (win.dropKeepsCopy ? Translation.tr("Drop to keep a copy") : Translation.tr("Drop to add")) : Translation.tr("Drag files, links, images\nor text to the screen edge")
                                    color: win.dragOver ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colSubtext
                                }
                            }
                        }
                    }

                    // Selection bar (space always reserved so tiles don't jump under the cursor)
                    RowLayout {
                        Layout.fillWidth: true
                        visible: Shelf.items.length > 0
                        opacity: Shelf.selectedCount > 0 ? 1 : 0
                        enabled: Shelf.selectedCount > 0
                        Behavior on opacity { animation: Appearance.animation.elementMoveFast.numberAnimation.createObject(this) }
                        spacing: 4
                        StyledText {
                            Layout.fillWidth: true
                            Layout.leftMargin: 4
                            text: Translation.tr("%1 selected · drag any of them").arg(Shelf.selectedCount)
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.small
                        }
                        HeaderButton {
                            text: "content_copy"
                            tip: Translation.tr("Copy as files (Ctrl+C)")
                            onClicked: Shelf.copyFiles(Object.keys(Shelf.selected))
                        }
                        HeaderButton {
                            text: "share"
                            tip: Translation.tr("Share")
                            onClicked: {
                                Shelf.refreshDevices();
                                win.menuPath = Object.keys(Shelf.selected)[0];
                            }
                        }
                        HeaderButton {
                            text: "delete"
                            tip: Translation.tr("Remove from shelf (Del)")
                            onClicked: Shelf.removePaths(Object.keys(Shelf.selected))
                        }
                    }
                }

                // Context menu (dim backdrop closes it)
                Rectangle {
                    anchors.fill: parent
                    radius: panel.radius
                    visible: win.menuPath !== ""
                    color: ColorUtils.transparentize(Appearance.m3colors.m3scrim, 0.55)
                    z: 9
                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.AllButtons
                        onClicked: win.menuPath = ""
                    }
                }
                Rectangle {
                    id: menu
                    visible: win.menuPath !== ""
                    readonly property var item: Shelf.items.find(i => i.path === win.menuPath) ?? null
                    readonly property var paths: win.menuPath ? Shelf.dragPaths(win.menuPath) : []
                    anchors.centerIn: parent
                    width: 260
                    height: menuCol.implicitHeight + 12
                    radius: Appearance.rounding.normal
                    color: Appearance.m3colors.m3surfaceContainerHigh
                    border.width: 1
                    border.color: Appearance.colors.colLayer0Border
                    z: 10

                    MouseArea { // swallow clicks
                        anchors.fill: parent
                    }

                    ColumnLayout {
                        id: menuCol
                        anchors {
                            left: parent.left
                            right: parent.right
                            top: parent.top
                            margins: 6
                        }
                        spacing: 0

                        StyledText {
                            Layout.fillWidth: true
                            Layout.margins: 8
                            elide: Text.ElideMiddle
                            text: menu.paths.length > 1 ? Translation.tr("%1 items").arg(menu.paths.length) : (menu.item?.name ?? "")
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.small
                        }
                        MenuEntry {
                            iconName: "open_in_new"
                            label: Translation.tr("Open")
                            onTriggered: menu.paths.forEach(p => Shelf.openItem(p))
                        }
                        MenuEntry {
                            iconName: "folder_open"
                            label: Translation.tr("Show in folder")
                            onTriggered: Shelf.showInFolder(menu.paths[0])
                        }
                        MenuEntry {
                            iconName: "content_paste"
                            label: menu.paths.length > 1 ? Translation.tr("Copy paths") : Translation.tr("Copy path")
                            onTriggered: Shelf.copyPaths(menu.paths)
                        }
                        MenuEntry {
                            iconName: "content_copy"
                            label: Translation.tr("Copy as file (paste in apps)")
                            onTriggered: Shelf.copyFiles(menu.paths)
                        }
                        MenuEntry {
                            visible: menu.paths.some(p => !(Shelf.items.find(i => i.path === p)?.stored))
                            iconName: "file_copy"
                            label: Translation.tr("Keep a copy on the shelf")
                            onTriggered: menu.paths.forEach(p => Shelf.keepCopy(p))
                        }
                        MenuEntry {
                            visible: Shelf.hasLocalSend
                            iconName: "send"
                            label: Translation.tr("Send with LocalSend")
                            onTriggered: Shelf.shareLocalSend(menu.paths)
                        }
                        Repeater {
                            model: Shelf.kdeDevices
                            delegate: MenuEntry {
                                required property var modelData
                                iconName: "phonelink"
                                label: Translation.tr("Send to %1").arg(modelData.name)
                                onTriggered: Shelf.shareKde(modelData.id, menu.paths)
                            }
                        }
                        MenuEntry {
                            iconName: "delete"
                            label: Translation.tr("Remove from shelf")
                            onTriggered: Shelf.removePaths(menu.paths)
                        }
                    }
                }
            }

            // ---------------- Components ----------------
            component HeaderButton: IconToolbarButton {
                id: hb
                property string tip
                Layout.fillHeight: false
                implicitHeight: 34
                opacity: enabled ? 1 : 0.4
                StyledToolTip {
                    text: hb.tip
                    visible: hb.hovered && hb.tip.length > 0
                }
            }

            component MenuEntry: RippleButton {
                id: me
                property string iconName
                property string label
                signal triggered
                Layout.fillWidth: true
                implicitHeight: 38
                buttonRadius: Appearance.rounding.small
                onClicked: {
                    me.triggered();
                    win.menuPath = "";
                }
                contentItem: RowLayout {
                    spacing: 10
                    MaterialSymbol {
                        Layout.leftMargin: 8
                        text: me.iconName
                        iconSize: 20
                        color: Appearance.m3colors.m3onSurface
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: me.label
                        elide: Text.ElideRight
                        color: Appearance.m3colors.m3onSurface
                    }
                }
            }

            component ShelfTile: Item {
                id: tile
                required property var modelData
                required property int index
                readonly property bool selected: !!Shelf.selected[modelData.path]
                readonly property var paths: Shelf.dragPaths(modelData.path)
                width: grid.cellWidth
                height: grid.cellHeight

                Rectangle {
                    id: tileBg
                    anchors.fill: parent
                    anchors.margins: 3
                    radius: Appearance.rounding.normal
                    color: tile.selected ? Appearance.colors.colPrimaryContainer : tileMouse.containsMouse ? Appearance.colors.colLayer1Hover : "transparent"
                    opacity: tileMouse.drag.active ? 0.5 : 1
                    Behavior on color { animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this) }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.margins: 6
                        spacing: 4

                        Item {
                            id: thumbBox
                            Layout.alignment: Qt.AlignHCenter
                            implicitWidth: 72
                            implicitHeight: 72

                            Rectangle {
                                anchors.fill: parent
                                radius: Appearance.rounding.small
                                color: Appearance.colors.colLayer2
                                visible: !thumb.visible
                                MaterialSymbol {
                                    anchors.centerIn: parent
                                    text: tile.modelData.missing ? "link_off" : Shelf.iconFor(tile.modelData)
                                    iconSize: 36
                                    color: Appearance.colors.colOnLayer2
                                }
                            }
                            StyledImage {
                                id: thumb
                                anchors.fill: parent
                                visible: Shelf.isImage(tile.modelData) && !tile.modelData.missing && status === Image.Ready
                                source: Shelf.isImage(tile.modelData) ? Shelf.fileUrl(tile.modelData.path) : ""
                                sourceSize: Qt.size(144, 144)
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                                layer.enabled: true
                                layer.effect: OpacityMask {
                                    maskSource: Rectangle {
                                        width: thumb.width
                                        height: thumb.height
                                        radius: Appearance.rounding.small
                                    }
                                }
                            }
                            // Selection check
                            Rectangle {
                                visible: tile.selected
                                anchors {
                                    top: parent.top
                                    right: parent.right
                                    margins: -4
                                }
                                width: 22
                                height: 22
                                radius: 11
                                color: Appearance.colors.colPrimary
                                MaterialSymbol {
                                    anchors.centerIn: parent
                                    text: "check"
                                    iconSize: 16
                                    color: Appearance.colors.colOnPrimary
                                }
                            }
                            // Multi-drag count
                            Rectangle {
                                visible: tile.selected && tile.paths.length > 1 && tileMouse.drag.active
                                anchors.centerIn: parent
                                width: 30
                                height: 30
                                radius: 15
                                color: Appearance.colors.colPrimary
                                StyledText {
                                    anchors.centerIn: parent
                                    text: tile.paths.length
                                    color: Appearance.colors.colOnPrimary
                                }
                            }
                        }
                        StyledText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: tile.modelData.name
                            elide: Text.ElideMiddle
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: tile.selected ? Appearance.colors.colOnPrimaryContainer : Appearance.colors.colOnLayer0
                        }
                        StyledText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            text: tile.modelData.missing ? Translation.tr("Missing") : Shelf.sizeLabel(tile.modelData)
                            font.pixelSize: Appearance.font.pixelSize.smallest
                            color: tile.modelData.missing ? Appearance.colors.colError : Appearance.colors.colSubtext
                        }
                    }
                }

                // Invisible drag source carrying the files to other apps
                Item {
                    id: dragProxy
                    width: 1
                    height: 1
                    Drag.active: tileMouse.drag.active
                    Drag.dragType: Drag.Automatic
                    Drag.supportedActions: Qt.CopyAction | Qt.LinkAction
                    Drag.proposedAction: Qt.CopyAction
                    Drag.mimeData: ({
                        "text/uri-list": Shelf.uriList(tile.paths),
                        "text/plain": tile.paths.join("\n")
                    })
                    Drag.onDragStarted: win.draggingOut = true
                    Drag.onDragFinished: dropAction => {
                        win.draggingOut = false;
                        dragProxy.x = 0;
                        dragProxy.y = 0;
                    }
                }

                MouseArea {
                    id: tileMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton | Qt.RightButton | Qt.MiddleButton
                    cursorShape: drag.active ? Qt.ClosedHandCursor : Qt.PointingHandCursor
                    drag.target: dragProxy
                    drag.threshold: 6
                    onPressed: mouse => {
                        if (mouse.button === Qt.LeftButton)
                            tileBg.grabToImage(r => dragProxy.Drag.imageSource = r.url, Qt.size(tileBg.width, tileBg.height));
                    }
                    onClicked: mouse => {
                        if (mouse.button === Qt.RightButton) {
                            Shelf.refreshDevices();
                            win.menuPath = tile.modelData.path;
                        } else if (mouse.button === Qt.MiddleButton) {
                            Shelf.remove(tile.modelData.path);
                        } else {
                            Shelf.toggleSelect(tile.modelData.path);
                        }
                    }
                    onDoubleClicked: mouse => {
                        if (mouse.button === Qt.LeftButton) {
                            Shelf.toggleSelect(tile.modelData.path); // undo the first click's toggle
                            Shelf.openItem(tile.modelData.path);
                        }
                    }
                }
                StyledToolTip {
                    text: tile.modelData.path
                    visible: tileMouse.containsMouse && !tileMouse.drag.active && !tileMouse.pressed
                }
            }
        }
    }
}

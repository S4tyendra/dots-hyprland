pragma Singleton
pragma ComponentBehavior: Bound

import qs.modules.common
import qs.modules.common.functions
import QtQuick
import Quickshell
import Quickshell.Io

/**
 * Drop shelf: a temporary holding area for files you drag between apps.
 * Items reference files in place; downloads, dropped text and "kept copies" live in storeDir.
 */
Singleton {
    id: root

    readonly property string stateDir: FileUtils.trimFileProtocol(`${Directories.state}/user`)
    readonly property string storeDir: `${stateDir}/shelf`
    readonly property string listPath: `${stateDir}/shelf.json`
    readonly property string helper: Quickshell.shellPath("scripts/shelf/shelf.py")

    property var items: []          // [{ path, name, mime, isDir, size, stored, added, missing? }]
    property var selected: ({})     // path -> true
    property bool open: false       // pinned open (shortcut / click)
    property bool busy: importer.running || importer.queue.length > 0
    property string lastError: ""
    readonly property int selectedCount: Object.keys(selected).length

    function load() {} // force instantiation

    onLastErrorChanged: if (lastError.length > 0) errorTimer.restart()
    Timer {
        id: errorTimer
        interval: 8000
        onTriggered: root.lastError = ""
    }

    function fileUrl(path) {
        return "file://" + path.split("/").map(s => encodeURIComponent(s)).join("/");
    }
    function uriList(paths) {
        return paths.map(p => fileUrl(p)).join("\r\n") + "\r\n";
    }
    function isImage(it) {
        return (it.mime ?? "").startsWith("image/") && !(it.mime ?? "").includes("icon");
    }
    function iconFor(it) {
        const m = it.mime ?? "";
        if (it.isDir) return "folder";
        if (m.startsWith("image/")) return "image";
        if (m.startsWith("video/")) return "movie";
        if (m.startsWith("audio/")) return "music_note";
        if (m === "application/pdf") return "picture_as_pdf";
        if (m.includes("zip") || m.includes("tar") || m.includes("compressed") || m.includes("7z") || m.includes("rar")) return "folder_zip";
        if (m.startsWith("text/") || m.includes("json") || m.includes("xml") || m.includes("javascript")) return "description";
        if (m.includes("android.package")) return "android";
        return "draft";
    }
    function sizeLabel(it) {
        if (it.isDir) return Translation.tr("Folder");
        const s = it.size ?? 0;
        if (s < 1024) return `${s} B`;
        if (s < 1048576) return `${(s / 1024).toFixed(0)} KB`;
        if (s < 1073741824) return `${(s / 1048576).toFixed(1)} MB`;
        return `${(s / 1073741824).toFixed(2)} GB`;
    }

    // ---------- mutations ----------
    function _save() {
        listFile.setText(JSON.stringify(root.items));
    }
    // Clipboard additions: re-copied items jump to the front; only the newest N clipboard images are kept
    function _mergeClipboard(newItems) {
        const paths = new Set(newItems.map(i => i.path));
        let list = [...newItems, ...root.items.filter(i => !paths.has(i.path))];
        const keep = Math.max(0, Config.options.shelf.clipboard.imageCount);
        let seen = 0;
        const drop = [];
        list = list.filter(i => {
            if (!i.clip) return true;
            if (++seen <= keep) return true;
            drop.push(i);
            return false;
        });
        for (const i of drop)
            if (i.path.startsWith(root.storeDir + "/")) Quickshell.execDetached(["rm", "-f", "--", i.path]);
        root.items = list;
        _save();
    }
    function _merge(newItems) {
        const have = new Set(root.items.map(i => i.path));
        const add = newItems.filter(i => !have.has(i.path));
        if (add.length === 0) return;
        root.items = [...add.reverse(), ...root.items];
        _save();
    }

    function addUrls(urls, copy) {
        const list = urls.map(u => u.toString()).filter(u => u.length > 0);
        if (list.length === 0) return;
        const args = ["python3", root.helper, "add", root.storeDir];
        if (copy || Config.options.shelf.copyOnDrop) args.push("--copy");
        importer.push({ cmd: [...args, ...list] });
    }
    function addText(text) {
        if (!text || text.trim().length === 0) return;
        importer.push({ text: text, cmd: ["python3", root.helper, "text", root.storeDir] });
    }
    function addImageData(buffer, ext) {
        const bytes = new Uint8Array(buffer);
        if (bytes.length === 0) return;
        const hex = new Array(bytes.length);
        for (let i = 0; i < bytes.length; i++) hex[i] = (bytes[i] < 16 ? "0" : "") + bytes[i].toString(16);
        importer.push({ text: hex.join(""), cmd: ["python3", root.helper, "image", root.storeDir, ext] });
    }
    function keepCopy(path) {
        const it = root.items.find(i => i.path === path);
        if (!it || it.stored) return;
        importer.push({ replacing: path, cmd: ["python3", root.helper, "copy", root.storeDir, path] });
    }

    function remove(path) {
        const it = root.items.find(i => i.path === path);
        root.items = root.items.filter(i => i.path !== path);
        if (root.selected[path]) {
            const s = Object.assign({}, root.selected); delete s[path]; root.selected = s;
        }
        // Delete our own copies (downloads, text, kept copies); never touch referenced originals
        if (it?.stored && it.path.startsWith(root.storeDir + "/"))
            Quickshell.execDetached(["rm", "-rf", "--", it.path]);
        _save();
    }
    function removePaths(paths) {
        for (const p of paths) remove(p);
    }
    function clear() {
        removePaths(root.items.map(i => i.path));
        root.selected = ({});
    }

    function toggleSelect(path) {
        const s = Object.assign({}, root.selected);
        if (s[path]) delete s[path]; else s[path] = true;
        root.selected = s;
    }
    function selectAll() {
        const s = {};
        for (const i of root.items) s[i.path] = true;
        root.selected = s;
    }
    function clearSelection() {
        root.selected = ({});
    }
    // Paths a drag/copy acts on: the selection if the item is part of it, else just the item
    function dragPaths(path) {
        if (root.selected[path] && root.selectedCount > 1)
            return root.items.filter(i => root.selected[i.path]).map(i => i.path);
        return [path];
    }

    // ---------- actions ----------
    function openItem(path) {
        Quickshell.execDetached(["xdg-open", path]);
    }
    function showInFolder(path) {
        Quickshell.execDetached(["dbus-send", "--session", "--print-reply", "--dest=org.freedesktop.FileManager1",
            "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1.ShowItems",
            `array:string:${root.fileUrl(path)}`, "string:"]);
    }
    function copyPaths(paths) {
        Quickshell.clipboardText = paths.join("\n");
    }
    function copyFiles(paths) {
        // Paste into a file manager / chat as real files
        Quickshell.execDetached(["sh", "-c", 'printf "%s" "$1" | wl-copy --type text/uri-list', "sh", root.uriList(paths)]);
    }
    // Sharing
    readonly property bool hasLocalSend: localSendCheck.found
    property var kdeDevices: []     // [{ id, name }]
    function refreshDevices() {
        if (!kdeCheck.running) kdeCheck.running = true;
    }
    function shareLocalSend(paths) {
        Quickshell.execDetached(["localsend", ...paths]);
    }
    function shareKde(deviceId, paths) {
        for (const p of paths)
            Quickshell.execDetached(["kdeconnect-cli", "-d", deviceId, "--share", p]);
    }
    Process {
        id: localSendCheck
        property bool found: false
        running: true
        command: ["sh", "-c", "command -v localsend || command -v localsend_app"]
        onExited: code => found = code === 0
    }
    Process {
        id: kdeCheck
        command: ["kdeconnect-cli", "-a", "--id-name-only"]
        stdout: StdioCollector {
            onStreamFinished: root.kdeDevices = text.split("\n").filter(l => l.trim().length > 0).map(l => {
                const i = l.indexOf(" ");
                return { id: l.slice(0, i), name: l.slice(i + 1) };
            })
        }
    }

    function refreshMissing() {
        if (root.items.length === 0) return;
        checker.command = ["python3", root.helper, "check", ...root.items.map(i => i.path)];
        checker.running = true;
    }

    // ---------- processes ----------
    // Jobs run one at a time: { cmd, text?, replacing? }
    Process {
        id: importer
        property var queue: []
        property var job: null
        property bool outDone: true
        stdinEnabled: true

        function push(job) {
            queue.push(job);
            next();
        }
        function next() {
            if (running || !outDone || queue.length === 0) return;
            job = queue.shift();
            outDone = false;
            command = job.cmd;
            stdinEnabled = true;
            running = true;
        }
        onStarted: {
            if (job?.text) write(job.text);
            stdinEnabled = false; // EOF
        }
        stdout: StdioCollector {
            onStreamFinished: {
                const job = importer.job;
                try {
                    const res = JSON.parse(text);
                    if (job?.replacing && res.items.length > 0) {
                        const fresh = res.items[0];
                        root.items = root.items.map(i => i.path === job.replacing ? fresh : i);
                        root._save();
                    } else {
                        root._merge(res.items);
                    }
                    root.lastError = res.errors.join("\n");
                } catch (e) {
                    root.lastError = `${e}`;
                }
                importer.outDone = true;
                Qt.callLater(importer.next);
            }
        }
        onExited: Qt.callLater(next)
    }

    // Watches the clipboard for copied files, paths and images
    readonly property string clipOpts: {
        const c = Config.options.shelf.clipboard;
        return ["files", "paths", "images"].filter(k => c[k] && !(k === "images" && c.imageCount <= 0)).join(",");
    }
    Process {
        id: clipWatcher
        running: Config.ready && Config.options.shelf.enable && root.clipOpts.length > 0
        command: ["python3", "-u", root.helper, "watch", root.storeDir, root.clipOpts]
        onClipOptsChanged: if (running) { running = false; clipRestart.restart(); }
        readonly property string clipOpts: root.clipOpts
        stdout: SplitParser {
            onRead: line => {
                try {
                    const res = JSON.parse(line);
                    if (res.items.length > 0) root._mergeClipboard(res.items);
                    if (res.errors.length > 0) root.lastError = res.errors.join("\n");
                } catch (e) {}
            }
        }
        stderr: SplitParser {
            onRead: line => console.log("[Shelf]", line)
        }
        onExited: clipRestart.restart()
    }
    Timer {
        id: clipRestart
        interval: 2000
        onTriggered: if (Config.ready && Config.options.shelf.enable && root.clipOpts.length > 0) clipWatcher.running = true
    }

    Process {
        id: checker
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const missing = new Set(JSON.parse(text).missing);
                    root.items = root.items.map(i => Object.assign({}, i, { missing: missing.has(i.path) }));
                } catch (e) {}
            }
        }
    }

    FileView {
        id: listFile
        path: root.listPath
        property bool initialized: false
        onLoaded: {
            // Only the first load matters: later "loaded" signals follow our own writes and may carry stale text
            if (initialized) return;
            initialized = true;
            try {
                root.items = JSON.parse(text());
            } catch (e) {
                root.items = [];
            }
            root.refreshMissing();
        }
        onLoadFailed: error => {
            if (error == FileViewError.FileNotFound && !initialized) {
                initialized = true;
                root.items = [];
                listFile.setText("[]");
            }
        }
    }

    IpcHandler {
        target: "shelf"
        function add(path: string): void {
            root.addUrls([path.startsWith("/") ? root.fileUrl(path) : path]);
        }
        function addText(text: string): void {
            root.addText(text);
        }
        function remove(path: string): void {
            root.remove(path);
        }
        function toggle(): void {
            root.open = !root.open;
        }
        function clear(): void {
            root.clear();
        }
    }
}

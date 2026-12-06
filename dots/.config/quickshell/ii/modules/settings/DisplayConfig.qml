import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.services
import qs.modules.common
import qs.modules.common.widgets

// Settings > Displays
// Windows-style monitor arrangement: drag to arrange, resolution/refresh rate, scale,
// rotation, optional per-screen workspace groups, and a "keep these settings?" countdown.
// Source of truth: ~/.config/hypr/displays.json -> scripts/hyprland/apply_displays.py writes
// ~/.config/hypr/monitors.lua (+ workspaces.lua if enabled) and reloads Hyprland.
ContentPage {
    id: page
    forceWidth: true

    property var live: []          // hyprctl monitors all -j
    property var displays: ({ primary: "", workspaceGroups: false, monitors: [] })
    readonly property string script: Quickshell.shellPath("scripts/hyprland/apply_displays.py")
    property bool dirty: false
    property string status: ""

    function parseMode(mode) {
        const m = /^(\d+)x(\d+)(?:@([\d.]+))?/.exec(mode || "");
        return m ? { w: Number(m[1]), h: Number(m[2]), hz: Number(m[3] || 60) } : { w: 1920, h: 1080, hz: 60 };
    }
    function liveFor(name) {
        return page.live.find(l => l.name === name);
    }
    function logicalSize(mon) {
        const p = parseMode(mon.mode);
        const s = Number(mon.scale) || 1;
        const rotated = (Number(mon.transform) || 0) % 2 === 1; // 90° / 270°
        const w = Math.round(p.w / s), h = Math.round(p.h / s);
        return rotated ? { w: h, h: w } : { w: w, h: h };
    }
    function setDisplays(d) {
        page.displays = JSON.parse(JSON.stringify(d)); // new object -> bindings refresh
    }
    function updateMonitor(name, changes) {
        const d = JSON.parse(JSON.stringify(page.displays));
        const mon = d.monitors.find(m => m.name === name);
        if (!mon) return;
        let changed = false;
        for (const k in changes) {
            if (mon[k] !== changes[k]) { mon[k] = changes[k]; changed = true; }
        }
        if (!changed) return;
        page.displays = d;
        page.dirty = true;
    }
    function setPrimary(name) {
        if (page.displays.primary === name) return;
        const d = JSON.parse(JSON.stringify(page.displays));
        d.primary = name;
        page.displays = d;
        page.dirty = true;
    }
    function workspaceRange(name) {
        const d = page.displays;
        const others = d.monitors.filter(m => m.name !== d.primary).sort((a, b) => (a.x - b.x) || (a.y - b.y));
        const order = [d.monitors.find(m => m.name === d.primary), ...others].filter(m => !!m);
        const g = order.findIndex(m => m.name === name);
        return g < 0 ? "" : `${g * 10 + 1}–${g * 10 + 10}`;
    }

    function reload() {
        loadProc.running = false;
        loadProc.running = true;
    }
    // ---------- "Keep these display settings?" ----------
    readonly property int confirmSeconds: 15
    property real pendingDeadline: 0     // unix seconds; 0 = nothing pending
    property int secondsLeft: 0
    readonly property bool confirmPending: pendingDeadline > 0

    function apply() {
        page.status = Translation.tr("Applying...");
        applyProc.command = ["python3", page.script, "--revert-after", String(page.confirmSeconds), JSON.stringify(page.displays)];
        applyProc.running = false;
        applyProc.running = true;
    }
    function keepChanges() {
        page.pendingDeadline = 0;
        confirmProc.running = false;
        confirmProc.running = true;
        page.status = Translation.tr("Display settings kept ✓");
        statusTimer.restart();
    }
    function revertChanges() {
        page.pendingDeadline = 0;
        page.status = Translation.tr("Reverting...");
        revertProc.running = false;
        revertProc.running = true;
    }

    Component.onCompleted: {
        reload();
        statusProc.running = true; // resume a countdown if one is already running
    }

    Process {
        id: confirmProc
        command: ["python3", page.script, "--confirm"]
    }
    Process {
        id: revertProc
        command: ["python3", page.script, "--revert"]
        onExited: {
            page.status = Translation.tr("Reverted to the previous settings");
            statusTimer.restart();
            page.reload();
        }
    }
    Process {
        id: statusProc
        command: ["python3", page.script, "--status"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const st = JSON.parse(text);
                    page.pendingDeadline = st.deadline ?? 0;
                    countdownTimer.tick();
                } catch (e) {}
            }
        }
    }
    Timer {
        id: countdownTimer
        interval: 250
        repeat: true
        running: page.confirmPending
        function tick() {
            if (!page.confirmPending) return;
            page.secondsLeft = Math.max(0, Math.ceil(page.pendingDeadline - Date.now() / 1000));
            if (page.secondsLeft <= 0) {
                // the background watchdog reverts; just refresh the page
                page.pendingDeadline = 0;
                page.status = Translation.tr("Reverted to the previous settings");
                statusTimer.restart();
                reloadLater.restart();
            }
        }
        onTriggered: tick()
    }
    Timer {
        id: reloadLater
        interval: 2500
        onTriggered: page.reload()
    }

    Process {
        id: loadProc
        command: ["bash", "-c", "hyprctl monitors all -j; echo '@@SPLIT@@'; cat \"$HOME/.config/hypr/displays.json\" 2>/dev/null"]
        stdout: StdioCollector {
            onStreamFinished: {
                const parts = text.split("@@SPLIT@@");
                let liveData = [];
                let saved = null;
                try { liveData = JSON.parse(parts[0]); } catch (e) { console.error("[Displays] " + e); }
                try { if (parts[1] && parts[1].trim().length) saved = JSON.parse(parts[1]); } catch (e) {}
                page.live = liveData;

                const monitors = liveData.map(l => {
                    const s = saved?.monitors?.find(m => m.name === l.name);
                    return s ? s : {
                        name: l.name,
                        mode: `${l.width}x${l.height}@${Number(l.refreshRate).toFixed(2)}`,
                        x: l.x, y: l.y, scale: l.scale, transform: l.transform ?? 0
                    };
                });
                let primary = saved?.primary;
                if (!monitors.find(m => m.name === primary)) primary = monitors.length ? monitors[0].name : "";
                page.setDisplays({ primary: primary, workspaceGroups: saved?.workspaceGroups ?? false, monitors: monitors });
                page.dirty = false;
            }
        }
    }
    Process {
        id: applyProc
        onExited: (code) => {
            page.dirty = false;
            if (code === 0) {
                page.status = "";
                page.pendingDeadline = Date.now() / 1000 + page.confirmSeconds;
                countdownTimer.tick();
            } else {
                page.status = Translation.tr("Failed to apply (exit code %1)").arg(code);
                statusTimer.restart();
            }
        }
    }
    Timer {
        id: statusTimer
        interval: 4000
        onTriggered: page.status = ""
    }

    // ---------- Windows-style arrangement ----------
    property string selected: ""
    property bool dragging: false
    property bool identifying: false
    property real viewK: 0.1
    property real viewOffX: 0
    property real viewOffY: 0

    // Order used for numbering (1 = main) and workspace groups
    function orderedNames() {
        const d = page.displays;
        const others = d.monitors.filter(m => m.name !== d.primary).sort((a, b) => (a.x - b.x) || (a.y - b.y));
        return [d.primary, ...others.map(m => m.name)].filter(n => d.monitors.some(m => m.name === n));
    }
    function numberOf(name) {
        return page.orderedNames().indexOf(name) + 1;
    }
    function computeView() {
        if (page.dragging || canvas.width <= 0) return;
        const ms = page.displays.monitors;
        if (!ms.length) return;
        const minX = Math.min(...ms.map(m => m.x)), minY = Math.min(...ms.map(m => m.y));
        const maxX = Math.max(...ms.map(m => m.x + page.logicalSize(m).w));
        const maxY = Math.max(...ms.map(m => m.y + page.logicalSize(m).h));
        const bbW = Math.max(1, maxX - minX), bbH = Math.max(1, maxY - minY);
        const k = Math.min((canvas.width - 120) / bbW, (canvas.height - 70) / bbH, 0.13);
        page.viewK = k;
        page.viewOffX = (canvas.width - bbW * k) / 2 - minX * k;
        page.viewOffY = (canvas.height - bbH * k) / 2 - minY * k;
    }
    onDisplaysChanged: {
        if (page.selected === "" || !page.displays.monitors.some(m => m.name === page.selected))
            page.selected = page.displays.primary;
        computeView();
    }

    // Snap a dropped monitor so it touches another one (like Windows does)
    function dropMonitor(name, rawX, rawY) {
        const d = JSON.parse(JSON.stringify(page.displays));
        const mon = d.monitors.find(m => m.name === name);
        const others = d.monitors.filter(m => m.name !== name);
        if (!mon) return;
        const ms = page.logicalSize(mon);
        const snapTol = 120; // logical px: align edges when this close
        let best = null;
        const consider = (x, y) => {
            const dist = Math.hypot(x - rawX, y - rawY);
            if (!best || dist < best.dist) best = { x: x, y: y, dist: dist };
        };
        const alignAxis = (val, oStart, oLen, len) => {
            // keep overlap, snap to start / end / center when close
            val = Math.max(oStart - len + 40, Math.min(oStart + oLen - 40, val));
            const targets = [oStart, oStart + oLen - len, oStart + (oLen - len) / 2];
            for (const t of targets) if (Math.abs(val - t) <= snapTol) return t;
            return val;
        };
        for (const o of others) {
            const os = page.logicalSize(o);
            consider(o.x + os.w, alignAxis(rawY, o.y, os.h, ms.h));   // right of o
            consider(o.x - ms.w, alignAxis(rawY, o.y, os.h, ms.h));   // left of o
            consider(alignAxis(rawX, o.x, os.w, ms.w), o.y + os.h);   // below o
            consider(alignAxis(rawX, o.x, os.w, ms.w), o.y - ms.h);   // above o
        }
        if (!best) best = { x: rawX, y: rawY };
        mon.x = Math.round(best.x);
        mon.y = Math.round(best.y);
        const minX = Math.min(...d.monitors.map(m => m.x));
        const minY = Math.min(...d.monitors.map(m => m.y));
        d.monitors.forEach(m => { m.x -= minX; m.y -= minY; });
        page.displays = d;
        page.dirty = true;
    }

    function setRotation(name, transform) {
        const d = JSON.parse(JSON.stringify(page.displays));
        const mon = d.monitors.find(m => m.name === name);
        if (!mon || (Number(mon.transform) || 0) === transform) return;
        mon.transform = transform;
        page.displays = d;
        page.dirty = true;
        // size changed: snap the other screens back against it
        for (const n of page.orderedNames()) {
            if (n === page.displays.primary) continue;
            const m = page.displays.monitors.find(mm => mm.name === n);
            page.dropMonitor(n, m.x, m.y);
        }
    }

    // "Identify": big number on every physical screen
    Variants {
        model: page.identifying ? Quickshell.screens : []
        PanelWindow {
            required property var modelData
            screen: modelData
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            implicitWidth: 260
            implicitHeight: 260
            Rectangle {
                anchors.fill: parent
                radius: Appearance.rounding.verylarge
                color: Appearance.colors.colPrimary
                StyledText {
                    anchors.centerIn: parent
                    text: page.numberOf(modelData.name)
                    color: Appearance.colors.colOnPrimary
                    font.pixelSize: 170
                    font.weight: Font.DemiBold
                }
            }
        }
    }
    Timer {
        id: identifyTimer
        interval: 2500
        onTriggered: page.identifying = false
    }

    ContentSection {
        icon: "desktop_windows"
        title: Translation.tr("Rearrange your displays")

        StyledText {
            Layout.fillWidth: true
            wrapMode: Text.Wrap
            color: Appearance.colors.colSubtext
            text: Translation.tr("Drag the screens to match how they sit on your desk, then click Apply. Click a screen to change its settings below.")
        }

        Rectangle {
            id: canvas
            Layout.fillWidth: true
            implicitHeight: 260
            radius: Appearance.rounding.normal
            color: Appearance.colors.colLayer1
            clip: true
            onWidthChanged: page.computeView()

            Repeater {
                model: page.displays.monitors.length
                delegate: Rectangle {
                    id: box
                    required property int index
                    readonly property var mon: page.displays.monitors[index] ?? ({ name: "", mode: "", x: 0, y: 0, scale: 1 })
                    readonly property var lsize: page.logicalSize(mon)
                    readonly property bool isSelected: mon.name === page.selected

                    function rebind() {
                        box.x = Qt.binding(() => page.viewOffX + box.mon.x * page.viewK);
                        box.y = Qt.binding(() => page.viewOffY + box.mon.y * page.viewK);
                    }
                    Component.onCompleted: rebind()
                    width: lsize.w * page.viewK - 4
                    height: lsize.h * page.viewK - 4
                    z: dragArea.drag.active ? 10 : (isSelected ? 2 : 1)
                    radius: 8
                    color: isSelected ? Appearance.colors.colPrimary : Appearance.colors.colSecondaryContainer
                    border.width: dragArea.containsMouse ? 2 : 0
                    border.color: Appearance.colors.colPrimary
                    Behavior on color {
                        animation: Appearance.animation.elementMoveFast.colorAnimation.createObject(this)
                    }

                    StyledText {
                        anchors.centerIn: parent
                        anchors.verticalCenterOffset: -8
                        text: page.numberOf(box.mon.name)
                        font.pixelSize: Math.min(48, box.height * 0.45)
                        font.weight: Font.DemiBold
                        color: box.isSelected ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSecondaryContainer
                    }
                    StyledText {
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: 6
                        text: box.mon.name + (box.mon.name === page.displays.primary ? "  ★" : "")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: box.isSelected ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSecondaryContainer
                    }

                    StyledText {
                        anchors.top: parent.top
                        anchors.horizontalCenter: parent.horizontalCenter
                        anchors.topMargin: 4
                        visible: (Number(box.mon.transform) || 0) !== 0
                        text: ["", "90°", "180°", "270°"][(Number(box.mon.transform) || 0) % 4]
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: box.isSelected ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSecondaryContainer
                    }

                    MouseArea {
                        id: dragArea
                        anchors.fill: parent
                        hoverEnabled: true
                        preventStealing: true
                        cursorShape: drag.active ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                        drag.target: box
                        drag.threshold: 4
                        onPressed: {
                            page.selected = box.mon.name;
                            page.dragging = true;
                        }
                        onReleased: {
                            const wasDragged = drag.active || Math.abs(box.x - (page.viewOffX + box.mon.x * page.viewK)) > 1 || Math.abs(box.y - (page.viewOffY + box.mon.y * page.viewK)) > 1;
                            if (wasDragged) {
                                const rawX = (box.x - page.viewOffX) / page.viewK;
                                const rawY = (box.y - page.viewOffY) / page.viewK;
                                page.dragging = false;
                                page.dropMonitor(box.mon.name, rawX, rawY);
                            } else {
                                page.dragging = false;
                            }
                            box.rebind();
                            page.computeView();
                        }
                        onCanceled: {
                            page.dragging = false;
                            box.rebind();
                        }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            RippleButtonWithIcon {
                materialIcon: "pin"
                mainText: Translation.tr("Identify")
                onClicked: {
                    page.identifying = true;
                    identifyTimer.restart();
                }
            }
            Item { Layout.fillWidth: true }
        }

        ConfigSwitch {
            buttonIcon: "view_column_2"
            text: Translation.tr("Give each screen its own workspaces (main: 1–10, next: 11–20, …)")
            checked: page.displays.workspaceGroups
            onCheckedChanged: {
                if (checked === page.displays.workspaceGroups) return;
                const d = JSON.parse(JSON.stringify(page.displays));
                d.workspaceGroups = checked;
                page.displays = d;
                page.dirty = true;
            }
        }
    }

    // ---------- Settings of the selected display ----------
    ContentSection {
        id: monSection
        readonly property var modelData: page.displays.monitors.find(m => m.name === page.selected) ?? ({ name: "", mode: "", x: 0, y: 0, scale: 1 })
        readonly property var liveMon: page.liveFor(modelData.name)
        readonly property bool isPrimary: modelData.name === page.displays.primary
        readonly property var modeList: (liveMon?.availableModes ?? []).map(s => s.replace(/Hz$/, ""))
        onModelDataChanged: {
            // spin boxes lose their bindings once used; resync them
            if (xSpin.value !== modelData.x) xSpin.value = modelData.x;
            if (ySpin.value !== modelData.y) ySpin.value = modelData.y;
        }

        icon: isPrimary ? "monitor" : "tv_displays"
        title: Translation.tr("Display %1").arg(page.numberOf(modelData.name)) + `  ·  ${modelData.name}${liveMon ? " · " + liveMon.make + " " + liveMon.model : ""}`
            + (page.displays.workspaceGroups ? "  ·  " + Translation.tr("workspaces %1").arg(page.workspaceRange(modelData.name)) : "")

        ConfigSwitch {
            buttonIcon: "star"
            text: page.displays.workspaceGroups ? Translation.tr("Make this the main display (workspaces 1–10)") : Translation.tr("Make this the main display")
            checked: monSection.isPrimary
            enabled: !monSection.isPrimary
            onCheckedChanged: {
                if (checked && !monSection.isPrimary) page.setPrimary(monSection.modelData.name);
            }
        }

        ContentSubsection {
            title: Translation.tr("Resolution & refresh rate")
            StyledComboBox {
                buttonIcon: "aspect_ratio"
                model: monSection.modeList.map(s => {
                    const p = page.parseMode(s);
                    return `${p.w} × ${p.h}  @  ${p.hz.toFixed(2).replace(/\.?0+$/, "")} Hz`;
                })
                currentIndex: {
                    const cur = page.parseMode(monSection.modelData.mode);
                    let best = -1, bestDiff = 1e9;
                    monSection.modeList.forEach((s, i) => {
                        const p = page.parseMode(s);
                        if (p.w !== cur.w || p.h !== cur.h) return;
                        const diff = Math.abs(p.hz - cur.hz);
                        if (diff < bestDiff) { bestDiff = diff; best = i; }
                    });
                    return best;
                }
                onActivated: index => page.updateMonitor(monSection.modelData.name, { mode: monSection.modeList[index] })
            }
        }

        ContentSubsection {
            title: Translation.tr("Display orientation")
            ConfigSelectionArray {
                currentValue: Number(monSection.modelData.transform) || 0
                onSelected: newValue => page.setRotation(monSection.modelData.name, newValue)
                options: [
                    { displayName: Translation.tr("Landscape"), icon: "crop_landscape", value: 0 },
                    { displayName: Translation.tr("Portrait"), icon: "crop_portrait", value: 1 },
                    { displayName: Translation.tr("Landscape (flipped)"), icon: "screen_rotation", value: 2 },
                    { displayName: Translation.tr("Portrait (flipped)"), icon: "screen_rotation_alt", value: 3 },
                ]
            }
        }

        ContentSubsection {
            id: wpSection
            title: Translation.tr("Wallpaper position on this screen")
            tooltip: Translation.tr("When the wallpaper's shape doesn't match the screen (like a landscape picture on a portrait screen), choose which part is shown. Drag the bright box or use the sliders. Changes show right away.")

            readonly property string screenName: monSection.modelData.name
            readonly property string wpPath: {
                const p = Config.options.background.wallpaperPath;
                return /\.(mp4|webm|mkv|avi|mov)$/i.test(p) ? Config.options.background.thumbnailPath : p;
            }
            readonly property var lsize: page.logicalSize(monSection.modelData) // follows pending rotation/scale
            readonly property real imgW: wpImage.implicitWidth
            readonly property real imgH: wpImage.implicitHeight
            readonly property real zoom: Config.options.background.parallax.workspaceZoom || 1
            // Fraction of the picture the screen sees (same maths as Background.qml)
            readonly property real coverScale: (imgW > 0 && imgH > 0) ? Math.max(lsize.w / imgW, lsize.h / imgH) * zoom : 1
            readonly property real visW: imgW > 0 ? Math.min(1, lsize.w / (coverScale * imgW)) : 1
            readonly property real visH: imgH > 0 ? Math.min(1, lsize.h / (coverScale * imgH)) : 1
            readonly property bool canMoveX: visW < 0.995
            readonly property bool canMoveY: visH < 0.995

            readonly property var savedEntry: (Config.options.background.wallpaperCrop ?? []).find(e => e && e.screen === screenName)
            property real fx: 0.5
            property real fy: 0.5
            // Sliders only count as user input once the page has settled
            // (on creation they briefly report values from their default 0–1 range)
            property bool ready: false
            function pushSliders() {
                xSlider.value = fx * 100;
                ySlider.value = fy * 100;
            }
            function syncFromConfig() {
                ready = false;
                fx = Number(savedEntry?.x ?? 0.5);
                fy = Number(savedEntry?.y ?? 0.5);
                Qt.callLater(() => {
                    pushSliders();
                    ready = true;
                });
            }
            onScreenNameChanged: syncFromConfig()
            // sliders lose their bindings once dragged; push the value back into them
            onFxChanged: if (Math.abs(xSlider.value - fx * 100) > 0.5) xSlider.value = fx * 100
            onFyChanged: if (Math.abs(ySlider.value - fy * 100) > 0.5) ySlider.value = fy * 100
            Component.onCompleted: syncFromConfig()
            function setPos(x, y) {
                fx = Math.max(0, Math.min(1, x));
                fy = Math.max(0, Math.min(1, y));
                cropSaveTimer.restart();
            }
            function save() {
                const list = (Config.options.background.wallpaperCrop ?? []).filter(e => e && e.screen !== screenName);
                list.push({ screen: screenName, x: Math.round(fx * 1000) / 1000, y: Math.round(fy * 1000) / 1000 });
                Config.options.background.wallpaperCrop = list;
            }
            Timer {
                id: cropSaveTimer
                interval: 120
                onTriggered: wpSection.save()
            }

            StyledText {
                visible: !wpSection.canMoveX && !wpSection.canMoveY && wpImage.status === Image.Ready
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                color: Appearance.colors.colSubtext
                text: Translation.tr("The wallpaper fits this screen almost exactly, so there's nothing to move.")
            }

            // Preview: whole wallpaper, the part this screen shows is bright
            Item {
                Layout.fillWidth: true
                implicitHeight: wpImage.status === Image.Ready ? Math.min(240, width * wpSection.imgH / Math.max(1, wpSection.imgW)) : 0
                visible: wpImage.status === Image.Ready

                Item {
                    id: previewBox
                    anchors.centerIn: parent
                    height: parent.height
                    width: height * wpSection.imgW / Math.max(1, wpSection.imgH)

                    Image {
                        id: wpImage
                        anchors.fill: parent
                        source: wpSection.wpPath ? "file://" + wpSection.wpPath : ""
                        sourceSize.width: 640
                        fillMode: Image.Stretch
                        asynchronous: true
                        smooth: true
                    }
                    // Dim everything...
                    Rectangle {
                        anchors.fill: parent
                        color: "#000000"
                        opacity: 0.55
                    }
                    // ...except the visible part
                    Item {
                        id: visibleRect
                        x: (1 - wpSection.visW) * wpSection.fx * previewBox.width
                        y: (1 - wpSection.visH) * wpSection.fy * previewBox.height
                        width: wpSection.visW * previewBox.width
                        height: wpSection.visH * previewBox.height
                        clip: true
                        Image {
                            x: -visibleRect.x
                            y: -visibleRect.y
                            width: previewBox.width
                            height: previewBox.height
                            source: wpImage.source
                            sourceSize.width: 640
                            asynchronous: true
                            smooth: true
                        }
                        Rectangle {
                            anchors.fill: parent
                            color: "transparent"
                            border.width: 3
                            border.color: Appearance.colors.colPrimary
                            radius: 4
                        }
                        StyledText {
                            anchors.centerIn: parent
                            text: page.numberOf(wpSection.screenName)
                            font.pixelSize: Math.min(40, parent.height * 0.3)
                            font.weight: Font.DemiBold
                            color: "white"
                            style: Text.Outline
                            styleColor: "#80000000"
                        }
                    }
                    MouseArea {
                        anchors.fill: parent
                        preventStealing: true
                        enabled: wpSection.canMoveX || wpSection.canMoveY
                        cursorShape: enabled ? (pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor) : Qt.ArrowCursor
                        function moveTo(mx, my) {
                            // centre the bright box on the mouse
                            const nx = wpSection.canMoveX ? (mx / width - wpSection.visW / 2) / (1 - wpSection.visW) : wpSection.fx;
                            const ny = wpSection.canMoveY ? (my / height - wpSection.visH / 2) / (1 - wpSection.visH) : wpSection.fy;
                            wpSection.setPos(nx, ny);
                        }
                        onPressed: mouse => moveTo(mouse.x, mouse.y)
                        onPositionChanged: mouse => { if (pressed) moveTo(mouse.x, mouse.y); }
                    }
                }
            }

            ConfigSlider {
                id: xSlider
                visible: wpSection.canMoveX
                text: Translation.tr("Left ↔ Right")
                buttonIcon: "swap_horiz"
                from: 0
                to: 100
                stopIndicatorValues: [50]
                value: wpSection.fx * 100
                onValueChanged: {
                    if (wpSection.ready && Math.abs(value / 100 - wpSection.fx) > 0.001) wpSection.setPos(value / 100, wpSection.fy);
                }
            }
            ConfigSlider {
                id: ySlider
                visible: wpSection.canMoveY
                text: Translation.tr("Top ↕ Bottom")
                buttonIcon: "swap_vert"
                from: 0
                to: 100
                stopIndicatorValues: [50]
                value: wpSection.fy * 100
                onValueChanged: {
                    if (wpSection.ready && Math.abs(value / 100 - wpSection.fy) > 0.001) wpSection.setPos(wpSection.fx, value / 100);
                }
            }
            RippleButtonWithIcon {
                visible: wpSection.canMoveX || wpSection.canMoveY
                materialIcon: "center_focus_strong"
                mainText: Translation.tr("Center")
                onClicked: wpSection.setPos(0.5, 0.5)
            }
        }

        ContentSubsection {
            title: Translation.tr("Scale")
            ConfigSelectionArray {
                currentValue: Number(monSection.modelData.scale)
                onSelected: newValue => page.updateMonitor(monSection.modelData.name, { scale: newValue })
                options: [1, 1.25, 1.5, 1.6, 2].map(s => ({ displayName: s + "×", value: s }))
            }
        }

        ContentSubsection {
            title: Translation.tr("Exact position (px)")
            ConfigRow {
                uniform: true
                ConfigSpinBox {
                    id: xSpin
                    icon: "swap_horiz"
                    text: "X"
                    from: -16000
                    to: 16000
                    stepSize: 10
                    value: monSection.modelData.x
                    onValueChanged: page.updateMonitor(monSection.modelData.name, { x: value })
                }
                ConfigSpinBox {
                    id: ySpin
                    icon: "swap_vert"
                    text: "Y"
                    from: -16000
                    to: 16000
                    stepSize: 10
                    value: monSection.modelData.y
                    onValueChanged: page.updateMonitor(monSection.modelData.name, { y: value })
                }
            }
        }
    }

    ContentSection {
        icon: "done_all"
        title: Translation.tr("Apply")

        Rectangle {
            id: confirmCard
            visible: page.confirmPending
            Layout.fillWidth: true
            implicitHeight: confirmCol.implicitHeight + 32
            radius: Appearance.rounding.normal
            color: Appearance.colors.colPrimaryContainer

            ColumnLayout {
                id: confirmCol
                anchors {
                    left: parent.left
                    right: parent.right
                    verticalCenter: parent.verticalCenter
                    margins: 16
                }
                spacing: 10
                StyledText {
                    text: Translation.tr("Keep these display settings?")
                    font.pixelSize: Appearance.font.pixelSize.larger
                    font.weight: Font.Medium
                    color: Appearance.colors.colOnPrimaryContainer
                }
                StyledText {
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    text: Translation.tr("Reverting to previous display settings in %1 seconds.").arg(page.secondsLeft)
                    color: Appearance.colors.colOnPrimaryContainer
                }
                RowLayout {
                    spacing: 8
                    RippleButtonWithIcon {
                        materialIcon: "check"
                        mainText: Translation.tr("Keep changes")
                        onClicked: page.keepChanges()
                    }
                    RippleButtonWithIcon {
                        materialIcon: "undo"
                        mainText: Translation.tr("Revert")
                        onClicked: page.revertChanges()
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 8
            RippleButtonWithIcon {
                materialIcon: "check"
                mainText: Translation.tr("Apply")
                enabled: page.dirty && !applyProc.running && !page.confirmPending
                onClicked: page.apply()
            }
            RippleButtonWithIcon {
                materialIcon: "undo"
                mainText: Translation.tr("Discard changes")
                enabled: page.dirty
                onClicked: page.reload()
            }
            Item { Layout.fillWidth: true }
            StyledText {
                text: page.status !== "" ? page.status : (page.dirty ? Translation.tr("Unsaved changes") : "")
                color: Appearance.colors.colSubtext
            }
        }
    }
}

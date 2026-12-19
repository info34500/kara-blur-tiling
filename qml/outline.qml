/*
    Custom tiling (snap) preview for KWin 6, blurred variant.
    Based on the original by Martin Gräßlin / Kai Uwe Broulik.

    Architecture
    ------------
    KWin hides AND DESTROYS the root window of this file as soon as the
    preview should disappear (OutlineVisual::hide), so no exit animation is
    possible there. Here the root window stays empty and invisible; the
    preview is drawn in a second window ("preview"), created without a
    parent, which KWin leaves alone. This makes it possible to:
      - keep the preview after the drop, until the window has taken the size
        of the zone (otherwise the wallpaper shows for an instant);
      - slide the preview from one zone to another (quarter, half,
        maximized).

    Blur: the "preview" window covers the whole screen and is never resized
    (resizing it on every frame made the preview stutter). Only the rectangle
    inside it moves. Its position is published in the blurRect property; the
    C++ effect copies it on every frame into kwin_blur, the area blurred by
    KWin's Blur effect. That blur is rectangular, hence the square corners.

    The "preview" window carries the outlinePreview property, which the C++
    effect "Tiling Preview Under the Window" uses to recognize it and draw it
    under the dragged window.

    Original: /usr/share/kwin/outline/plasma/outline.qml
    To go back to the original: delete this file, then log out and back in.

    SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
*/
import QtQuick
import QtQuick.Window as QuickWindow
import org.kde.kwin
import org.kde.kirigami as Kirigami

QuickWindow.Window {
    id: root

    // --- Settings ------------------------------------------------------------
    readonly property color fillColor: Qt.rgba(0.20, 0.20, 0.20, 0.60)   // gray, translucent (blur below)
    //                                         ↑ brightness (0 = black, 1 = white)   ↑ opacity
    readonly property bool useAccentColor: true  // true = the theme's accent color instead of fillColor
    readonly property real accentOpacity: 0.60   // opacity of the accent color (blur below)
    readonly property bool useThemeColor: false  // true = the color scheme's background (light or dark) instead of fillColor
    readonly property real themeOpacity: 0.60    // opacity of the color scheme color (useAccentColor takes priority)
    readonly property real highlight: 0          // top highlight (0 = none); such a faint gradient shows horizontal bands
    readonly property real borderWidth: 1        // border width in px (0 = none)
    readonly property color borderColor: "white" // border color

    readonly property int moveDuration: 280      // ms; lower = faster
    readonly property int moveEasing: Easing.OutQuart  // fast start, soft landing
    readonly property int fadeInDuration: 180    // ms
    readonly property int fadeOutDuration: 220   // ms
    readonly property int graceDelay: 90         // ms to wait before the fade-out
    readonly property int resizeTimeout: 350     // max ms to wait for the window to resize
    readonly property int margin: 8              // px gap from the screen edges
    // Square corners: KWin's blur is rectangular, rounded corners would leave
    // bare blur showing in each corner
    readonly property real cornerRadius: 0
    // Thirds on the top edge: the left and right parts of the edge offer the
    // left and right thirds; the middle maximizes, or offers the center third
    // when sliding along the edge from a third or from a top quarter.
    // Dragging the window out of a third gives it back its original size.
    readonly property bool enableThirds: true
    readonly property real sideThirdZone: 0.25   // width of each side part of the edge (fraction)
    // -------------------------------------------------------------------------

    // Colors of the active color scheme (System Settings → Colors); they follow
    // changes made in System Settings
    Kirigami.Theme.colorSet: Kirigami.Theme.Window
    Kirigami.Theme.inherit: false
    readonly property color accent: Kirigami.Theme.highlightColor
    readonly property color themeBackground: Kirigami.Theme.backgroundColor
    // Color actually used
    readonly property color previewColor: useAccentColor
        ? Qt.rgba(accent.r, accent.g, accent.b, accentOpacity)
        : useThemeColor
            ? Qt.rgba(themeBackground.r, themeBackground.g, themeBackground.b, themeOpacity)
            : fillColor

    // Root window: controlled (and destroyed) by KWin, never shown.
    flags: Qt.BypassWindowManagerHint | Qt.FramelessWindowHint
    color: "transparent"
    visible: false
    width: 1
    height: 1

    property var preview: null

    property bool animationEnabled: false
    property real fade: 0

    // Animated geometry of the preview
    property real gx: 0
    property real gy: 0
    property real gw: 1
    property real gh: 1

    // After the drop: the window we wait for to resize, and the target zone
    property var watched: null
    property rect zone: Qt.rect(0, 0, 0, 0)

    // Thirds. KWin only knows halves, quarters and maximize: when it offers
    // "maximize" (top edge), the preview may show a third instead; after the
    // drop (KWin maximizes the window), the window is moved into that third.
    property var lastZone: null                  // previous zone during this drag
    property bool topEdge: false                 // KWin offers "maximize" right now
    property bool sliding: false                 // came along the edge from a third or a top quarter
    property rect maxArea: Qt.rect(0, 0, 0, 0)   // the usable area of that screen
    property bool thirdMode: false               // a third is offered right now
    property rect dragStartGeometry: Qt.rect(0, 0, 0, 0)  // its size before the snap
    property var placed: ({})                    // windows placed in a third, to restore on drag
    property int thirdIndex: 1                   // 0 = left, 1 = center, 2 = right
    property bool thirdPending: false            // dropped on a third, window not placed yet
    property rect pendingThird: Qt.rect(0, 0, 0, 0)
    property int thirdAttempts: 0

    function previewShown() {
        return preview !== null && preview.visible;
    }

    function sameRect(a, b) {
        return Math.abs(a.x - b.x) <= 2 && Math.abs(a.y - b.y) <= 2
            && Math.abs(a.width - b.width) <= 2 && Math.abs(a.height - b.height) <= 2;
    }

    // q is a top quarter of the full zone g (same top edge, half the size)
    function isTopQuarterOf(q, g) {
        return Math.abs(q.y - g.y) <= 2
            && Math.abs(q.width * 2 - g.width) <= 4 && Math.abs(q.height * 2 - g.height) <= 4
            && q.x >= g.x - 2 && q.x + q.width <= g.x + g.width + 2;
    }

    function thirdRect(i) {
        const a = maxArea;
        const w = Math.round(a.width / 3);
        const x = a.x + i * w;
        const width = (i === 2) ? a.width - 2 * w : w;
        return Qt.rect(x, a.y, width, a.height);
    }

    // KWin's "maximize" zone: the cursor is on the top edge, away from the
    // left and right edges (where KWin offers halves and quarters)
    function isMaximizeZone(g) {
        const c = Workspace.cursorPos;
        return g.width > 0 && c.y <= g.y + 6 && c.x > g.x + 20 && c.x < g.x + g.width - 20;
    }

    // Part of the top edge under the cursor: 0 = left, 1 = middle, 2 = right
    function edgePart() {
        const a = maxArea;
        const x = Workspace.cursorPos.x - a.x;
        if (x < a.width * sideThirdZone) {
            return 0;
        }
        if (x > a.width * (1 - sideThirdZone)) {
            return 2;
        }
        return 1;
    }

    // Third offered on the top edge, from the cursor position
    function updateEdgeThird() {
        const part = edgePart();
        if (part !== 1) {
            sliding = true;      // from now on, the middle offers the center third
        }
        thirdMode = sliding;     // middle reached directly: maximize
        if (thirdMode) {
            thirdIndex = part;
        }
    }

    // Called for each new zone offered by KWin during a drag
    function updateMode(g) {
        if (!enableThirds) {
            thirdMode = false;
            return;
        }
        topEdge = isMaximizeZone(g);
        if (!topEdge) {
            sliding = false;
            thirdMode = false;
        } else {
            if (lastZone && isTopQuarterOf(lastZone, g)) {
                sliding = true;  // slid along the edge from a top quarter
            }
            maxArea = g;
            updateEdgeThird();
        }
        lastZone = g;
    }

    function resetThirds() {
        lastZone = null;
        topEdge = false;
        sliding = false;
        thirdMode = false;
    }

    // Remember a window placed in a third: it gets its original size back
    // as soon as it is dragged again (like KWin does for its own tiles)
    function rememberOriginal(w, third) {
        const g = dragStartGeometry;
        if (!w || g.width <= 0 || g.height <= 0 || sameRect(g, third)) {
            return;
        }
        const key = w.internalId.toString();
        forgetOriginal(key);
        const onStart = function () { root.restoreOriginal(w, key); };
        const onClosed = function () { root.forgetOriginal(key); };
        w.interactiveMoveResizeStarted.connect(onStart);
        w.closed.connect(onClosed);
        placed[key] = {
            third: third,
            width: g.width,
            height: g.height,
            disconnect: function () {
                try {
                    w.interactiveMoveResizeStarted.disconnect(onStart);
                    w.closed.disconnect(onClosed);
                } catch (e) {
                }
            }
        };
    }

    function forgetOriginal(key) {
        const rec = placed[key];
        if (rec) {
            rec.disconnect();
            delete placed[key];
        }
    }

    function restoreOriginal(w, key) {
        const rec = placed[key];
        forgetOriginal(key);
        if (!rec || !w.move) {
            return;  // a resize, not a move
        }
        const g = w.frameGeometry;
        if (!sameRect(g, rec.third)) {
            return;  // resized by hand since: keep it
        }
        // Keep the cursor at the same relative spot, as KWin does for its tiles
        const c = Workspace.cursorPos;
        const rx = (c.x - g.x) / g.width;
        const ry = (c.y - g.y) / g.height;
        w.frameGeometry = Qt.rect(Math.round(c.x - rx * rec.width), Math.round(c.y - ry * rec.height),
                                  rec.width, rec.height);
    }

    // Target zone shrunk by the margin
    function target() {
        const r = thirdMode ? thirdRect(thirdIndex) : outline.geometry;
        const m = Math.min(margin, r.width / 4, r.height / 4);
        return Qt.rect(r.x + m, r.y + m, r.width - 2 * m, r.height - 2 * m);
    }

    function moveTo(r) {
        gx = r.x; gy = r.y; gw = r.width; gh = r.height;
    }

    function jumpTo(r) {
        animationEnabled = false;
        moveTo(r);
        animationEnabled = true;
    }

    function activate() {
        stopWaiting();
        if (!preview) {
            return;
        }
        if (!preview.visible && !hideSequence.running) {
            // A new drag: remember the window and its size before the snap
            const parent = outline.visualParentGeometry;
            dragStartGeometry = Qt.rect(parent.x, parent.y, parent.width, parent.height);
        }
        updateMode(outline.geometry);
        if (hideSequence.running || preview.visible) {
            // Zone change: the preview slides from where it is to the new
            // zone
            hideSequence.stop();
            animationEnabled = true;
            moveTo(target());
        } else {
            const parent = outline.visualParentGeometry;
            if (parent.width > 0 && parent.height > 0) {
                jumpTo(parent);           // starts from the dragged window…
                preview.visible = true;
                moveTo(target());         // …and opens toward the target zone
            } else {
                jumpTo(target());
                preview.visible = true;
            }
        }
        fadeOut.stop();
        fadeIn.from = fade;
        fadeIn.restart();
    }

    function deactivate() {
        fadeIn.stop();
        if (thirdMode) {
            // Possibly a drop on a third: decided in decideHide()
            pendingThird = thirdRect(thirdIndex);
            thirdPending = true;
            thirdAttempts = 0;
            zone = pendingThird;
        } else {
            zone = outline.geometry;
        }
        thirdMode = false;
        // Let KWin finish handling the drop before deciding
        Qt.callLater(decideHide);
    }

    function matchesZone(g) {
        return Math.abs(g.x - zone.x) <= 4 && Math.abs(g.y - zone.y) <= 4
            && Math.abs(g.width - zone.width) <= 4 && Math.abs(g.height - zone.height) <= 4;
    }

    // Window dropped but not resized yet: the preview stays visible until the
    // window has taken the size of the zone.
    function decideHide() {
        if (outline.active || !previewShown()) {
            return;
        }
        let wait = false;
        try {
            const w = Workspace.activeWindow;
            if (thirdPending) {
                if (w && w.move === false) {
                    placeInThird(w);      // dropped on a third
                } else {
                    thirdPending = false; // still dragging: the cursor only left the edge
                    zone = outline.geometry;
                }
            }
            if (w && w.move === false && !matchesZone(w.frameGeometry)) {
                watched = w;
                wait = true;
            }
        } catch (e) {
            console.warn("outline: cannot track the window:", e);
        }
        if (wait) {
            resizeTimer.restart();
        } else {
            hideSequence.restart();
        }
    }

    // KWin maximizes the window on the drop: un-maximize it straight into the
    // third (the "restore" geometry), and set its geometry in case it did not
    // move there.
    function placeInThird(w) {
        thirdAttempts++;
        try {
            w.setMaximize(false, false, pendingThird);
            if (!sameRect(w.frameGeometry, pendingThird)) {
                w.frameGeometry = pendingThird;
            }
            if (thirdAttempts === 1) {
                rememberOriginal(w, pendingThird);
            }
        } catch (e) {
            console.warn("outline: cannot place the window in a third:", e);
            thirdPending = false;
        }
    }

    function stopWaiting() {
        watched = null;
        resizeTimer.stop();
        thirdPending = false;
    }

    function resizeDone() {
        stopWaiting();
        hideSequence.restart();
    }

    Component.onCompleted: {
        // No parent: when KWin destroys the root window, the preview survives.
        preview = previewComponent.createObject(null);
        if (outline.active) {
            activate();
        }
    }

    Connections {
        target: outline
        function onActiveChanged() {
            if (outline.active) {
                root.activate();
            } else {
                root.deactivate();
            }
        }
        function onGeometryChanged() {
            if (outline.active && root.previewShown()) {
                root.updateMode(outline.geometry);
                root.moveTo(root.target());
            }
        }
    }

    // While a third is offered, the preview follows the cursor along the edge
    Connections {
        target: Workspace
        function onCursorPosChanged() {
            if (root.topEdge && root.enableThirds && outline.active && root.previewShown()) {
                const wasThird = root.thirdMode;
                const wasIndex = root.thirdIndex;
                root.updateEdgeThird();
                if (root.thirdMode !== wasThird || root.thirdIndex !== wasIndex) {
                    root.moveTo(root.target());
                }
            }
        }
    }

    Connections {
        target: root.watched
        ignoreUnknownSignals: true
        function onFrameGeometryChanged() {
            if (!root.watched) {
                return;
            }
            const g = root.watched.frameGeometry;
            if (root.matchesZone(g)) {
                root.resizeDone();
            } else if (root.thirdPending && root.thirdAttempts < 3 && root.sameRect(g, root.maxArea)) {
                // KWin maximized the window after our first attempt: try again
                root.placeInThird(root.watched);
            }
        }
    }

    // Safety net: in case the window never takes exactly the size of the zone
    Timer {
        id: resizeTimer
        interval: root.resizeTimeout
        onTriggered: {
            // Trace for tuning: the window did not take the size of the zone
            if (root.watched) {
                const g = root.watched.frameGeometry;
                console.warn("outline: wait timed out, window", g.x, g.y, g.width, g.height,
                             "zone", root.zone.x, root.zone.y, root.zone.width, root.zone.height);
            }
            root.resizeDone();
        }
    }

    Behavior on gx { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }
    Behavior on gy { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }
    Behavior on gw { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }
    Behavior on gh { enabled: root.animationEnabled; NumberAnimation { duration: root.moveDuration; easing.type: root.moveEasing } }

    NumberAnimation {
        id: fadeIn
        target: root
        property: "fade"
        to: 1
        duration: root.fadeInDuration
        easing.type: Easing.OutCubic
    }

    SequentialAnimation {
        id: hideSequence
        PauseAnimation { duration: root.graceDelay }
        NumberAnimation {
            id: fadeOut
            target: root
            property: "fade"
            to: 0
            duration: root.fadeOutDuration
            easing.type: Easing.InCubic
        }
        ScriptAction {
            script: {
                if (root.preview) {
                    root.preview.visible = false;
                }
                root.animationEnabled = false;
                root.resetThirds();
            }
        }
    }

    Component {
        id: previewComponent

        QuickWindow.Window {
            id: previewWindow

            // Recognized by the C++ effect "Tiling Preview Under the Window"
            property bool outlinePreview: true

            // On a drop on a third, KWin first maximizes the window (before
            // the preview is even told about the drop), then the preview
            // moves it into the third. The C++ effect does not paint the
            // dropped window until it has the size of this rect, so the
            // maximized step never shows (X11 apps, like VLC, showed it).
            // Set as soon as a third is shown, while dragging.
            property rect hideWindowRect: root.thirdPending ? root.pendingThird
                : (root.thirdMode ? root.thirdRect(root.thirdIndex) : Qt.rect(0, 0, 0, 0))

            // The whole screen (all screens), fixed: never resized
            readonly property rect area: Workspace.virtualScreenGeometry

            // Area to blur, in window coordinates: the animated rectangle.
            // The C++ effect passes it to KWin's Blur effect on every frame.
            // To disable the blur: comment this line out with "//".
            // The "Blur" effect must be enabled in Desktop Effects.
            property rect blurRect: Qt.rect(panel.x, panel.y, panel.width, panel.height)

            // Transparent to input: it covers the whole screen
            flags: Qt.BypassWindowManagerHint | Qt.FramelessWindowHint | Qt.WindowTransparentForInput
            color: "transparent"
            opacity: root.fade
            visible: false

            x: area.x
            y: area.y
            width: Math.max(1, area.width)
            height: Math.max(1, area.height)

            // Only this rectangle moves
            Item {
                id: panel
                x: root.gx - previewWindow.area.x
                y: root.gy - previewWindow.area.y
                width: Math.max(1, root.gw)
                height: Math.max(1, root.gh)
                opacity: root.fade

                // Background
                Rectangle {
                    anchors.fill: parent
                    radius: Math.min(root.cornerRadius, width / 2, height / 2)
                    color: root.previewColor
                }

                // Faint highlight at the top, like an acrylic material
                Rectangle {
                    anchors.fill: parent
                    radius: Math.min(root.cornerRadius, width / 2, height / 2)
                    visible: root.highlight > 0
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: Qt.rgba(1, 1, 1, root.highlight) }
                        GradientStop { position: 0.4; color: "transparent" }
                    }
                }

                // Border, above the background and the highlight
                Rectangle {
                    anchors.fill: parent
                    radius: Math.min(root.cornerRadius, width / 2, height / 2)
                    visible: root.borderWidth > 0
                    color: "transparent"
                    border.width: root.borderWidth
                    border.color: root.borderColor
                }
            }
        }
    }
}

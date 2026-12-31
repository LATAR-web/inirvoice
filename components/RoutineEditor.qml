pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.modules.common.widgets
import "../state"

// Visual iNiR-Settings-style Voice Routine Builder:
// - Live Dictate Phrase button + Name, Aliases & Icon picker
// - Ordered multi-step pipeline with up/down reorder + Live ▶ Test Draft button
// - Visual "+ Add Action" menu: iNiR Shell, Installed Apps, Web & Video (Browser / Background Audio / Video),
//   Voice TTS / Notifications / Timers / Delays, and Custom Shell.
ColumnLayout {
    id: root
    spacing: 10

    property string editId: ""
    property string draftName: ""
    property string draftPhrase: ""
    property string draftAliases: ""
    property string draftIcon: "rocket_launch"
    property bool draftEnabled: true
    property var draftActions: []

    property string pickerTab: "inir"     // inir | apps | web | extras | shell
    property string inirSubCat: "focus"   // focus | shell | media | tools
    property string webMode: "url"        // url | media_audio | media_video
    property string appQuery: ""

    signal cancelled()
    signal saved()

    readonly property bool canSave: root.draftPhrase.trim().length > 0 && (root.draftActions?.length ?? 0) > 0
    readonly property bool isDictatingPhrase: VoiceState.recording && VoiceState.captureIntent === "phrase"

    Connections {
        target: VoiceState
        function onPhraseDictated(txt: string): void {
            if (!root.visible) return
            root.draftPhrase = txt
            if (!root.draftName.trim()) {
                root.draftName = txt.charAt(0).toUpperCase() + txt.slice(1)
            }
        }
    }

    readonly property var filteredApps: {
        const all = VoiceState.installedApps || []
        const q = root.appQuery.trim().toLowerCase()
        if (!q) return all.slice(0, 40)
        return all.filter(a =>
            String(a.name || "").toLowerCase().indexOf(q) >= 0 ||
            String(a.exec || "").toLowerCase().indexOf(q) >= 0 ||
            String(a.category || "").toLowerCase().indexOf(q) >= 0
        ).slice(0, 40)
    }

    readonly property var filteredShellActions: {
        return (VoiceState.availableShellActions || []).filter(a => a.cat === root.inirSubCat)
    }

    function loadDraft(obj: var): void {
        const r = obj || {}
        root.editId = String(r.id || "")
        root.draftName = String(r.name || "")
        root.draftPhrase = String(r.phrase || "")
        root.draftAliases = String(r.aliases || "")
        root.draftIcon = String(r.icon || "rocket_launch")
        root.draftEnabled = r.enabled !== false
        root.draftActions = Array.isArray(r.actions) ? r.actions.slice() : []
        root.appQuery = ""
        if (!VoiceState.appsLoaded) VoiceState.refreshApps()
    }

    function pushAction(act: var): void {
        root.draftActions = (root.draftActions || []).concat([act])
    }

    function removeAction(idx: int): void {
        root.draftActions = (root.draftActions || []).filter((_, i) => i !== idx)
    }

    function moveAction(idx: int, delta: int): void {
        const list = (root.draftActions || []).slice()
        const target = idx + delta
        if (target < 0 || target >= list.length) return
        const tmp = list[idx]
        list[idx] = list[target]
        list[target] = tmp
        root.draftActions = list
    }

    function typeBadge(t: string): string {
        if (t === "app") return "APP"
        if (t === "url") return "WEB"
        if (t === "media_audio") return "AUDIO"
        if (t === "media_video") return "VIDEO"
        if (t === "shell_action") return "iNiR"
        if (t === "timer") return "TIMER"
        if (t === "speak") return "TTS"
        if (t === "notify") return "MSG"
        if (t === "wait") return "WAIT"
        return "SH"
    }

    function badgeColor(t: string): color {
        if (t === "media_audio" || t === "media_video") return VoiceStyle.success
        if (t === "url") return VoiceStyle.accent
        if (t === "speak" || t === "notify") return VoiceStyle.warning
        return VoiceStyle.accent
    }

    // ── Top Sticky Header (VoiceButton Back · Title · ▶ Test · Save) ──
    RowLayout {
        Layout.fillWidth: true
        spacing: 7

        VoiceButton {
            compact: true
            glyph: "arrow_back"
            text: VoiceState.tr("routines.back")
            onClicked: root.cancelled()
        }

        StyledText {
            Layout.fillWidth: true
            text: VoiceStyle.say(root.editId ? VoiceState.tr("routines.editTitle") : VoiceState.tr("routines.newTitle"))
            color: VoiceStyle.text
            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
            font.pixelSize: VoiceStyle.typeLabel
            font.weight: VoiceStyle.weight(Font.Bold)
            elide: Text.ElideRight
        }

        VoiceButton {
            visible: (root.draftActions?.length ?? 0) > 0
            compact: true
            selected: true
            glyph: "play_arrow"
            text: VoiceState.tr("routines.testBtn")
            onClicked: VoiceState.testRoutineDraft(root.draftActions)
        }

        VoiceButton {
            compact: true
            emphasized: true
            enabled: root.canSave
            glyph: "check"
            text: VoiceState.tr("routines.saveRoutine")
            onClicked: {
                VoiceState.saveRoutine({
                    id: root.editId,
                    name: root.draftName.trim() || root.draftPhrase.trim(),
                    phrase: root.draftPhrase.trim(),
                    aliases: root.draftAliases.trim(),
                    icon: root.draftIcon,
                    enabled: root.draftEnabled,
                    actions: root.draftActions
                })
                root.saved()
            }
        }
    }

    // ── Scrollable Builder Body ──
    Flickable {
        Layout.fillWidth: true
        Layout.fillHeight: true
        contentWidth: width
        contentHeight: bodyCol.implicitHeight + 10
        clip: true
        boundsBehavior: Flickable.StopAtBounds

        ColumnLayout {
            id: bodyCol
            width: parent.width
            spacing: 10

            // ── 1. Trigger & Identity Card ──
            VoicePlate {
                Layout.fillWidth: true
                implicitHeight: trigCol.implicitHeight + 22
                radius: VoiceStyle.radiusCard
                color: VoiceStyle.fill
                lit: root.isDictatingPhrase

                ColumnLayout {
                    id: trigCol
                    anchors.fill: parent
                    anchors.margins: 11
                    spacing: 8

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 7
                        Rectangle {
                            implicitWidth: 20; implicitHeight: 20
                            radius: VoiceStyle.pillRadius(height)
                            color: VoiceStyle.tintFill(VoiceStyle.accent)
                            Text { anchors.centerIn: parent; text: "1"; color: VoiceStyle.accent; font.family: VoiceStyle.fontMono; font.pixelSize: 10; font.weight: Font.Bold }
                        }
                        Text {
                            text: VoiceStyle.say(VoiceState.tr("routines.sectionTrigger"))
                            textFormat: Text.PlainText
                            color: VoiceStyle.text
                            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                            font.pixelSize: VoiceStyle.typeMeta
                            font.weight: Font.Bold
                            renderType: Text.NativeRendering
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 7

                        // Name field
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: 32
                            radius: VoiceStyle.radiusButton
                            color: VoiceStyle.surface
                            border.width: 1
                            border.color: nameInput.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                            TextInput {
                                id: nameInput
                                anchors.fill: parent
                                anchors.leftMargin: 8; anchors.rightMargin: 8
                                verticalAlignment: TextInput.AlignVCenter
                                color: VoiceStyle.text
                                font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                font.pixelSize: VoiceStyle.typeCaption
                                clip: true
                                text: root.draftName
                                onTextChanged: if (root.draftName !== text) root.draftName = text
                                Text {
                                    visible: !nameInput.text
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: VoiceState.tr("routines.namePlaceholder")
                                    color: VoiceStyle.muted
                                    font.pixelSize: VoiceStyle.typeCaption
                                }
                            }
                        }

                        // Voice Trigger Phrase field + inline Dictate Mic button!
                        Rectangle {
                            Layout.fillWidth: true
                            implicitHeight: 32
                            radius: VoiceStyle.radiusButton
                            color: VoiceStyle.surface
                            border.width: 1
                            border.color: root.isDictatingPhrase ? VoiceStyle.warning : (phraseInput.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline)

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 8; anchors.rightMargin: 4
                                spacing: 4

                                TextInput {
                                    id: phraseInput
                                    Layout.fillWidth: true
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: VoiceStyle.text
                                    font.family: VoiceStyle.fontMono
                                    font.pixelSize: VoiceStyle.typeCaption
                                    clip: true
                                    text: root.draftPhrase
                                    onTextChanged: if (root.draftPhrase !== text) root.draftPhrase = text
                                    Text {
                                        visible: !phraseInput.text
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: VoiceState.tr("routines.phrasePlaceholder")
                                        color: VoiceStyle.muted
                                        font.pixelSize: VoiceStyle.typeCaption
                                    }
                                }

                                MouseArea {
                                    implicitWidth: 24; implicitHeight: 24
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: VoiceState.startCapture("phrase", false)
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: VoiceStyle.pillRadius(height)
                                        color: root.isDictatingPhrase ? VoiceStyle.warning : VoiceStyle.tintFill(VoiceStyle.accent)
                                    }
                                    MaterialSymbol {
                                        visible: !VoiceStyle.isAnsi
                                        anchors.centerIn: parent
                                        text: root.isDictatingPhrase ? "stop" : "mic"
                                        iconSize: 14
                                        color: root.isDictatingPhrase ? VoiceStyle.inkOnAccent : VoiceStyle.accent
                                    }
                                    Text {
                                        visible: VoiceStyle.isAnsi
                                        anchors.centerIn: parent
                                        text: root.isDictatingPhrase ? "[]" : "M"
                                        color: root.isDictatingPhrase ? VoiceStyle.inkOnAccent : VoiceStyle.accent
                                        font.family: VoiceStyle.fontMono
                                        font.pixelSize: 10
                                    }
                                }
                            }
                        }
                    }

                    // Optional aliases
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 30
                        radius: VoiceStyle.radiusButton
                        color: VoiceStyle.surface
                        border.width: 1
                        border.color: aliasInput.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                        TextInput {
                            id: aliasInput
                            anchors.fill: parent
                            anchors.leftMargin: 8; anchors.rightMargin: 8
                            verticalAlignment: TextInput.AlignVCenter
                            color: VoiceStyle.text
                            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                            font.pixelSize: VoiceStyle.typeCaption
                            clip: true
                            text: root.draftAliases
                            onTextChanged: if (root.draftAliases !== text) root.draftAliases = text
                            Text {
                                visible: !aliasInput.text
                                anchors.verticalCenter: parent.verticalCenter
                                text: VoiceState.tr("routines.aliasesPlaceholder")
                                color: VoiceStyle.muted
                                font.pixelSize: VoiceStyle.typeCaption
                            }
                        }
                    }

                    // Icon selector row
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 5
                        visible: !VoiceStyle.isAnsi
                        Repeater {
                            model: ["rocket_launch", "self_improvement", "school", "sports_esports", "headphones", "work", "nightlight", "bolt", "public", "terminal"]
                            delegate: MouseArea {
                                id: icoBtn
                                required property string modelData
                                readonly property bool sel: root.draftIcon === modelData
                                implicitWidth: 28; implicitHeight: 28
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.draftIcon = icoBtn.modelData
                                Rectangle {
                                    anchors.fill: parent
                                    radius: VoiceStyle.radiusButton
                                    color: icoBtn.sel ? VoiceStyle.tintFill(VoiceStyle.accent) : (icoBtn.containsMouse ? VoiceStyle.fillHover : VoiceStyle.surface)
                                    border.width: 1
                                    border.color: icoBtn.sel ? VoiceStyle.accent : VoiceStyle.hairline
                                }
                                MaterialSymbol {
                                    anchors.centerIn: parent
                                    text: icoBtn.modelData
                                    iconSize: 15
                                    color: icoBtn.sel ? VoiceStyle.accent : VoiceStyle.subtext
                                }
                            }
                        }
                        Item { Layout.fillWidth: true }
                    }
                }
            }

            // ── 2. Actions Pipeline Card ──
            VoicePlate {
                Layout.fillWidth: true
                implicitHeight: stepsCol.implicitHeight + 22
                radius: VoiceStyle.radiusCard
                color: VoiceStyle.fill
                lit: (root.draftActions?.length ?? 0) > 0

                ColumnLayout {
                    id: stepsCol
                    anchors.fill: parent
                    anchors.margins: 11
                    spacing: 6

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 7
                        Rectangle {
                            implicitWidth: 20; implicitHeight: 20
                            radius: VoiceStyle.pillRadius(height)
                            color: VoiceStyle.tintFill(VoiceStyle.accent)
                            Text { anchors.centerIn: parent; text: "2"; color: VoiceStyle.accent; font.family: VoiceStyle.fontMono; font.pixelSize: 10; font.weight: Font.Bold }
                        }
                        Text {
                            text: VoiceStyle.say(`${VoiceState.tr("routines.sectionSteps")} (${root.draftActions?.length ?? 0})`)
                            textFormat: Text.PlainText
                            color: VoiceStyle.text
                            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                            font.pixelSize: VoiceStyle.typeMeta
                            font.weight: Font.Bold
                            renderType: Text.NativeRendering
                        }
                        Item { Layout.fillWidth: true }
                        Text {
                            text: VoiceStyle.say(VoiceState.tr("routines.orderHint"))
                            textFormat: Text.PlainText
                            color: VoiceStyle.muted
                            font.pixelSize: VoiceStyle.typeCaption
                            renderType: Text.NativeRendering
                        }
                    }

                    Text {
                        visible: (root.draftActions?.length ?? 0) === 0
                        Layout.fillWidth: true
                        text: VoiceStyle.say(VoiceState.tr("routines.stepsEmpty"))
                        textFormat: Text.PlainText
                        color: VoiceStyle.muted
                        font.pixelSize: VoiceStyle.typeCaption
                        wrapMode: Text.WordWrap
                        renderType: Text.NativeRendering
                    }

                    Repeater {
                        model: root.draftActions
                        delegate: Rectangle {
                            id: stepRow
                            required property var modelData
                            required property int index
                            readonly property color bCol: root.badgeColor(String(modelData?.type || ""))
                            Layout.fillWidth: true
                            implicitHeight: 32
                            radius: VoiceStyle.radiusButton
                            color: VoiceStyle.surface
                            border.width: 1
                            border.color: VoiceStyle.hairline

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: 8; anchors.rightMargin: 6
                                spacing: 7

                                Text {
                                    text: `${stepRow.index + 1}.`
                                    color: VoiceStyle.muted
                                    font.family: VoiceStyle.fontMono
                                    font.pixelSize: VoiceStyle.typeCaption
                                    font.weight: Font.Bold
                                }
                                MaterialSymbol {
                                    visible: !VoiceStyle.isAnsi
                                    text: VoiceState.actionIcon(stepRow.modelData)
                                    iconSize: 15
                                    color: stepRow.bCol
                                }
                                Rectangle {
                                    implicitWidth: badgeTxt.implicitWidth + 8
                                    implicitHeight: 17
                                    radius: 4
                                    color: VoiceStyle.tintFill(stepRow.bCol)
                                    Text {
                                        id: badgeTxt
                                        anchors.centerIn: parent
                                        text: root.typeBadge(String(stepRow.modelData?.type || ""))
                                        color: stepRow.bCol
                                        font.family: VoiceStyle.fontMono
                                        font.pixelSize: 9
                                        font.weight: Font.Bold
                                    }
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: VoiceState.actionSummary(stepRow.modelData)
                                    textFormat: Text.PlainText
                                    color: VoiceStyle.text
                                    font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                    font.pixelSize: VoiceStyle.typeCaption
                                    elide: Text.ElideRight
                                    renderType: Text.NativeRendering
                                }
                                MouseArea {
                                    visible: stepRow.index > 0
                                    implicitWidth: 20; implicitHeight: 20
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.moveAction(stepRow.index, -1)
                                    Text { anchors.centerIn: parent; text: "↑"; color: VoiceStyle.subtext; font.pixelSize: 12 }
                                }
                                MouseArea {
                                    visible: stepRow.index < (root.draftActions?.length ?? 0) - 1
                                    implicitWidth: 20; implicitHeight: 20
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.moveAction(stepRow.index, 1)
                                    Text { anchors.centerIn: parent; text: "↓"; color: VoiceStyle.subtext; font.pixelSize: 12 }
                                }
                                MouseArea {
                                    implicitWidth: 22; implicitHeight: 22
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.removeAction(stepRow.index)
                                    Text { anchors.centerIn: parent; text: "✕"; color: VoiceStyle.danger; font.pixelSize: 11 }
                                }
                            }
                        }
                    }
                }
            }

            // ── 3. Visual "+ Add Action" Menu (iNiR Settings Style!) ──
            VoicePlate {
                Layout.fillWidth: true
                implicitHeight: pickerCol.implicitHeight + 22
                radius: VoiceStyle.radiusCard
                color: VoiceStyle.fill

                ColumnLayout {
                    id: pickerCol
                    anchors.fill: parent
                    anchors.margins: 11
                    spacing: 9

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 7
                        Rectangle {
                            implicitWidth: 20; implicitHeight: 20
                            radius: VoiceStyle.pillRadius(height)
                            color: VoiceStyle.tintFill(VoiceStyle.accent)
                            Text { anchors.centerIn: parent; text: "3"; color: VoiceStyle.accent; font.family: VoiceStyle.fontMono; font.pixelSize: 10; font.weight: Font.Bold }
                        }
                        Text {
                            text: VoiceStyle.say(VoiceState.tr("routines.addActionTitle"))
                            textFormat: Text.PlainText
                            color: VoiceStyle.text
                            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                            font.pixelSize: VoiceStyle.typeMeta
                            font.weight: Font.Bold
                            renderType: Text.NativeRendering
                        }
                    }

                    // 5 Category Tabs: iNiR Shell | Apps | Web & Video | Extras | Shell
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 5

                        Repeater {
                            model: [
                                { id: "inir",   icon: "tune",          key: "routines.cat.inir" },
                                { id: "apps",   icon: "apps",          key: "routines.cat.apps" },
                                { id: "web",    icon: "smart_display", key: "routines.cat.web" },
                                { id: "extras", icon: "auto_awesome",  key: "routines.cat.extras" },
                                { id: "shell",  icon: "terminal",      key: "routines.cat.shell" }
                            ]
                            delegate: VoiceButton {
                                id: catTab
                                required property var modelData
                                Layout.fillWidth: true
                                compact: true
                                glyph: catTab.modelData.icon
                                text: VoiceState.tr(catTab.modelData.key)
                                selected: root.pickerTab === catTab.modelData.id
                                onClicked: {
                                    root.pickerTab = catTab.modelData.id
                                    if (catTab.modelData.id === "apps" && !VoiceState.appsLoaded) VoiceState.refreshApps()
                                }
                            }
                        }
                    }

                    // ── TAB A: iNiR Shell & System Actions ──
                    ColumnLayout {
                        visible: root.pickerTab === "inir"
                        Layout.fillWidth: true
                        spacing: 8

                        Flow {
                            Layout.fillWidth: true
                            spacing: 5
                            Repeater {
                                model: [
                                    { id: "focus", key: "routines.inir.focus" },
                                    { id: "shell", key: "routines.inir.shell" },
                                    { id: "media", key: "routines.inir.media" },
                                    { id: "tools", key: "routines.inir.tools" }
                                ]
                                delegate: MouseArea {
                                    id: subBtn
                                    required property var modelData
                                    readonly property bool sel: root.inirSubCat === modelData.id
                                    implicitWidth: subLbl.implicitWidth + 14
                                    implicitHeight: 24
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.inirSubCat = subBtn.modelData.id
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: VoiceStyle.pillRadius(height)
                                        color: subBtn.sel ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                        border.width: 1
                                        border.color: subBtn.sel ? VoiceStyle.accent : VoiceStyle.hairline
                                    }
                                    Text {
                                        id: subLbl
                                        anchors.centerIn: parent
                                        text: VoiceStyle.say(VoiceState.tr(subBtn.modelData.key))
                                        textFormat: Text.PlainText
                                        color: subBtn.sel ? VoiceStyle.accent : VoiceStyle.subtext
                                        font.pixelSize: VoiceStyle.typeCaption
                                        font.weight: subBtn.sel ? Font.Bold : Font.Normal
                                        renderType: Text.NativeRendering
                                    }
                                }
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 6
                            Repeater {
                                model: root.filteredShellActions
                                delegate: MouseArea {
                                    id: shAct
                                    required property var modelData
                                    implicitWidth: shActRow.implicitWidth + 14
                                    implicitHeight: 28
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.pushAction({ type: "shell_action", actionId: shAct.modelData.id })
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: VoiceStyle.radiusButton
                                        color: shAct.containsMouse ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                        border.width: 1
                                        border.color: shAct.containsMouse ? VoiceStyle.accent : VoiceStyle.hairline
                                    }
                                    RowLayout {
                                        id: shActRow
                                        anchors.centerIn: parent
                                        spacing: 5
                                        MaterialSymbol {
                                            visible: !VoiceStyle.isAnsi
                                            text: shAct.modelData.icon
                                            iconSize: 14
                                            color: shAct.containsMouse ? VoiceStyle.accent : VoiceStyle.subtext
                                        }
                                        Text {
                                            text: VoiceStyle.say(VoiceState.useSpanish ? shAct.modelData.es : shAct.modelData.en)
                                            textFormat: Text.PlainText
                                            color: shAct.containsMouse ? VoiceStyle.accent : VoiceStyle.text
                                            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                            font.pixelSize: VoiceStyle.typeCaption
                                            renderType: Text.NativeRendering
                                        }
                                        Text { text: "+"; color: VoiceStyle.accent; font.pixelSize: VoiceStyle.typeCaption; font.weight: Font.Bold }
                                    }
                                }
                            }
                        }
                    }

                    // ── TAB B: Installed Desktop App Picker (with Detected Defaults strip!) ──
                    ColumnLayout {
                        visible: root.pickerTab === "apps"
                        Layout.fillWidth: true
                        spacing: 7

                        // Quick 1-click pills for apps actually detected on THIS PC (default browser, notes, terminal, files...)
                        Flow {
                            visible: (VoiceState.detectedDefaultChips?.length ?? 0) > 0 && root.appQuery.trim().length === 0
                            Layout.fillWidth: true
                            spacing: 5
                            Repeater {
                                model: VoiceState.detectedDefaultChips
                                delegate: MouseArea {
                                    id: defChip
                                    required property var modelData
                                    implicitWidth: defRow.implicitWidth + 14
                                    implicitHeight: 24
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.pushAction({
                                        type: "app",
                                        name: defChip.modelData.name,
                                        exec: defChip.modelData.exec,
                                        desktopId: defChip.modelData.desktopId || "",
                                        terminal: Boolean(defChip.modelData.terminal)
                                    })
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: VoiceStyle.pillRadius(height)
                                        color: defChip.containsMouse ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                        border.width: 1
                                        border.color: defChip.containsMouse ? VoiceStyle.accent : VoiceStyle.hairline
                                    }
                                    RowLayout {
                                        id: defRow
                                        anchors.centerIn: parent
                                        spacing: 4
                                        MaterialSymbol { visible: !VoiceStyle.isAnsi; text: defChip.modelData.icon; iconSize: 13; color: VoiceStyle.accent }
                                        Text {
                                            text: defChip.modelData.name
                                            textFormat: Text.PlainText
                                            color: defChip.containsMouse ? VoiceStyle.accent : VoiceStyle.text
                                            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                            font.pixelSize: VoiceStyle.typeCaption
                                            renderType: Text.NativeRendering
                                        }
                                        Text { text: "+"; color: VoiceStyle.accent; font.pixelSize: VoiceStyle.typeCaption; font.weight: Font.Bold }
                                    }
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 30
                                radius: VoiceStyle.radiusButton
                                color: VoiceStyle.surface
                                border.width: 1
                                border.color: appSearchInput.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8; anchors.rightMargin: 8
                                    spacing: 6
                                    MaterialSymbol { visible: !VoiceStyle.isAnsi; text: "search"; iconSize: 15; color: VoiceStyle.muted }
                                    TextInput {
                                        id: appSearchInput
                                        Layout.fillWidth: true
                                        verticalAlignment: TextInput.AlignVCenter
                                        color: VoiceStyle.text
                                        font.pixelSize: VoiceStyle.typeCaption
                                        clip: true
                                        text: root.appQuery
                                        onTextChanged: root.appQuery = text
                                        Text {
                                            visible: !appSearchInput.text
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: VoiceState.tr("routines.searchApps")
                                            color: VoiceStyle.muted
                                            font.pixelSize: VoiceStyle.typeCaption
                                        }
                                    }
                                }
                            }
                            MouseArea {
                                implicitWidth: 30; implicitHeight: 30
                                cursorShape: Qt.PointingHandCursor
                                onClicked: VoiceState.refreshApps()
                                Rectangle { anchors.fill: parent; radius: VoiceStyle.radiusButton; color: VoiceStyle.surface; border.width: 1; border.color: VoiceStyle.hairline }
                                MaterialSymbol { visible: !VoiceStyle.isAnsi; anchors.centerIn: parent; text: "refresh"; iconSize: 15; color: VoiceStyle.text }
                                Text { visible: VoiceStyle.isAnsi; anchors.centerIn: parent; text: "R"; color: VoiceStyle.text; font.family: VoiceStyle.fontMono; font.pixelSize: 11 }
                            }
                        }

                        ListView {
                            Layout.fillWidth: true
                            implicitHeight: 156
                            clip: true
                            spacing: 4
                            model: root.filteredApps
                            delegate: MouseArea {
                                id: appItem
                                required property var modelData
                                width: ListView.view.width
                                height: 30
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.pushAction({
                                    type: "app",
                                    name: appItem.modelData.name,
                                    exec: appItem.modelData.exec,
                                    desktopId: appItem.modelData.desktopId || "",
                                    terminal: Boolean(appItem.modelData.terminal)
                                })
                                Rectangle {
                                    anchors.fill: parent
                                    radius: VoiceStyle.radiusButton
                                    color: appItem.containsMouse ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                    border.width: 1
                                    border.color: appItem.containsMouse ? VoiceStyle.accent : VoiceStyle.hairline
                                }
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: 8; anchors.rightMargin: 8
                                    spacing: 8
                                    MaterialSymbol { visible: !VoiceStyle.isAnsi; text: "apps"; iconSize: 14; color: VoiceStyle.accent }
                                    Text {
                                        Layout.fillWidth: true
                                        text: appItem.modelData.name
                                        textFormat: Text.PlainText
                                        color: VoiceStyle.text
                                        font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                        font.pixelSize: VoiceStyle.typeCaption
                                        font.weight: Font.Medium
                                        elide: Text.ElideRight
                                        renderType: Text.NativeRendering
                                    }
                                    Text {
                                        text: appItem.modelData.category || ""
                                        textFormat: Text.PlainText
                                        color: VoiceStyle.muted
                                        font.family: VoiceStyle.fontMono
                                        font.pixelSize: 10
                                        renderType: Text.NativeRendering
                                    }
                                    Text { text: "+ " + VoiceState.tr("action.add"); color: VoiceStyle.accent; font.pixelSize: VoiceStyle.typeCaption; font.weight: Font.Bold }
                                }
                            }
                        }
                    }

                    // ── TAB C: Web, Video & Background Audio (Browser / BG Audio / Video Window) ──
                    ColumnLayout {
                        visible: root.pickerTab === "web"
                        Layout.fillWidth: true
                        spacing: 8

                        // Mode selector: Open in Browser | Play Audio in Background (mpv) | Play Video (mpv)
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Repeater {
                                model: [
                                    { id: "url",         icon: "public",        key: "routines.webMode.browser" },
                                    { id: "media_audio", icon: "headphones",    key: "routines.webMode.bgAudio" },
                                    { id: "media_video", icon: "smart_display", key: "routines.webMode.video" }
                                ]
                                delegate: MouseArea {
                                    id: wmBtn
                                    required property var modelData
                                    readonly property bool sel: root.webMode === modelData.id
                                    Layout.fillWidth: true
                                    implicitHeight: 26
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.webMode = wmBtn.modelData.id
                                    Rectangle {
                                        anchors.fill: parent
                                        radius: VoiceStyle.pillRadius(height)
                                        color: wmBtn.sel ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                        border.width: 1
                                        border.color: wmBtn.sel ? VoiceStyle.accent : VoiceStyle.hairline
                                    }
                                    RowLayout {
                                        anchors.centerIn: parent
                                        spacing: 4
                                        MaterialSymbol { visible: !VoiceStyle.isAnsi; text: wmBtn.modelData.icon; iconSize: 13; color: wmBtn.sel ? VoiceStyle.accent : VoiceStyle.subtext }
                                        Text {
                                            text: VoiceStyle.say(VoiceState.tr(wmBtn.modelData.key))
                                            textFormat: Text.PlainText
                                            color: wmBtn.sel ? VoiceStyle.accent : VoiceStyle.subtext
                                            font.pixelSize: VoiceStyle.typeCaption
                                            font.weight: wmBtn.sel ? Font.Bold : Font.Normal
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Rectangle {
                                Layout.preferredWidth: 120
                                implicitHeight: 30
                                radius: VoiceStyle.radiusButton
                                color: VoiceStyle.surface
                                border.width: 1
                                border.color: webTitleIn.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                                TextInput {
                                    id: webTitleIn
                                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: VoiceStyle.text; font.pixelSize: VoiceStyle.typeCaption; clip: true
                                    Text { visible: !webTitleIn.text; anchors.verticalCenter: parent.verticalCenter; text: VoiceState.tr("routines.webTitlePh"); color: VoiceStyle.muted; font.pixelSize: VoiceStyle.typeCaption }
                                }
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 30
                                radius: VoiceStyle.radiusButton
                                color: VoiceStyle.surface
                                border.width: 1
                                border.color: webUrlIn.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                                TextInput {
                                    id: webUrlIn
                                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: VoiceStyle.text; font.family: VoiceStyle.fontMono; font.pixelSize: VoiceStyle.typeCaption; clip: true
                                    Text { visible: !webUrlIn.text; anchors.verticalCenter: parent.verticalCenter; text: VoiceState.tr("routines.webUrlPh"); color: VoiceStyle.muted; font.pixelSize: VoiceStyle.typeCaption }
                                }
                            }
                            MouseArea {
                                implicitWidth: addWebLbl.implicitWidth + 16; implicitHeight: 30
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    const u = webUrlIn.text.trim()
                                    if (!u) return
                                    root.pushAction({ type: root.webMode, title: webTitleIn.text.trim() || u, url: u })
                                    webTitleIn.text = ""
                                    webUrlIn.text = ""
                                }
                                Rectangle { anchors.fill: parent; radius: VoiceStyle.radiusButton; color: VoiceStyle.accent }
                                Text { id: addWebLbl; anchors.centerIn: parent; text: "+ " + VoiceState.tr("action.add"); color: VoiceStyle.inkOnAccent; font.pixelSize: VoiceStyle.typeCaption; font.weight: Font.Bold }
                            }
                        }

                        Flow {
                            Layout.fillWidth: true
                            spacing: 6
                            Repeater {
                                model: VoiceState.webPresets
                                delegate: MouseArea {
                                    id: wpBtn
                                    required property var modelData
                                    implicitWidth: wpRow.implicitWidth + 14; implicitHeight: 26
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: {
                                        const actType = (wpBtn.modelData.media && root.webMode !== "url") ? root.webMode : root.webMode
                                        root.pushAction({ type: actType, title: wpBtn.modelData.title, url: wpBtn.modelData.url })
                                    }
                                    Rectangle {
                                        anchors.fill: parent; radius: VoiceStyle.pillRadius(height)
                                        color: wpBtn.containsMouse ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                        border.width: 1; border.color: wpBtn.containsMouse ? VoiceStyle.accent : VoiceStyle.hairline
                                    }
                                    RowLayout {
                                        id: wpRow
                                        anchors.centerIn: parent; spacing: 4
                                        MaterialSymbol { visible: !VoiceStyle.isAnsi; text: wpBtn.modelData.icon; iconSize: 13; color: VoiceStyle.accent }
                                        Text { text: wpBtn.modelData.title; color: VoiceStyle.text; font.pixelSize: VoiceStyle.typeCaption; renderType: Text.NativeRendering }
                                    }
                                }
                            }
                        }
                    }

                    // ── TAB D: Extras (TTS Reply, Notification, Custom Timer, Wait/Delay) ──
                    ColumnLayout {
                        visible: root.pickerTab === "extras"
                        Layout.fillWidth: true
                        spacing: 8

                        RowLayout {
                            Layout.fillWidth: true; spacing: 6
                            Rectangle {
                                Layout.fillWidth: true; implicitHeight: 30; radius: VoiceStyle.radiusButton
                                color: VoiceStyle.surface; border.width: 1; border.color: speakActIn.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                                TextInput {
                                    id: speakActIn
                                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: VoiceStyle.text; font.pixelSize: VoiceStyle.typeCaption; clip: true
                                    Text { visible: !speakActIn.text; anchors.verticalCenter: parent.verticalCenter; text: VoiceState.tr("routines.speakPh"); color: VoiceStyle.muted; font.pixelSize: VoiceStyle.typeCaption }
                                }
                            }
                            MouseArea {
                                implicitWidth: addSpkLbl.implicitWidth + 14; implicitHeight: 30
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (!speakActIn.text.trim()) return
                                    root.pushAction({ type: "speak", text: speakActIn.text.trim() })
                                    speakActIn.text = ""
                                }
                                Rectangle { anchors.fill: parent; radius: VoiceStyle.radiusButton; color: VoiceStyle.accent }
                                Text { id: addSpkLbl; anchors.centerIn: parent; text: "+ TTS"; color: VoiceStyle.inkOnAccent; font.pixelSize: VoiceStyle.typeCaption; font.weight: Font.Bold }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true; spacing: 6
                            Rectangle {
                                Layout.fillWidth: true; implicitHeight: 30; radius: VoiceStyle.radiusButton
                                color: VoiceStyle.surface; border.width: 1; border.color: notifActIn.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                                TextInput {
                                    id: notifActIn
                                    anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                    verticalAlignment: TextInput.AlignVCenter
                                    color: VoiceStyle.text; font.pixelSize: VoiceStyle.typeCaption; clip: true
                                    Text { visible: !notifActIn.text; anchors.verticalCenter: parent.verticalCenter; text: VoiceState.tr("routines.notifyPh"); color: VoiceStyle.muted; font.pixelSize: VoiceStyle.typeCaption }
                                }
                            }
                            MouseArea {
                                implicitWidth: addNtfLbl.implicitWidth + 14; implicitHeight: 30
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (!notifActIn.text.trim()) return
                                    root.pushAction({ type: "notify", title: root.draftName.trim() || "iNiRVoice", text: notifActIn.text.trim() })
                                    notifActIn.text = ""
                                }
                                Rectangle { anchors.fill: parent; radius: VoiceStyle.radiusButton; color: VoiceStyle.surface; border.width: 1; border.color: VoiceStyle.accent }
                                Text { id: addNtfLbl; anchors.centerIn: parent; text: "+ " + VoiceState.tr("routines.notifyBtn"); color: VoiceStyle.accent; font.pixelSize: VoiceStyle.typeCaption; font.weight: Font.Bold }
                            }
                        }

                        Flow {
                            Layout.fillWidth: true; spacing: 6
                            Repeater {
                                model: [5, 15, 25, 45, 60]
                                delegate: MouseArea {
                                    id: tmChip
                                    required property int modelData
                                    implicitWidth: tmLbl.implicitWidth + 14; implicitHeight: 24
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.pushAction({ type: "timer", minutes: tmChip.modelData })
                                    Rectangle { anchors.fill: parent; radius: VoiceStyle.pillRadius(height); color: VoiceStyle.surface; border.width: 1; border.color: VoiceStyle.hairline }
                                    Text { id: tmLbl; anchors.centerIn: parent; text: `+ ${tmChip.modelData}m Timer`; color: VoiceStyle.text; font.family: VoiceStyle.fontMono; font.pixelSize: VoiceStyle.typeCaption }
                                }
                            }
                            Repeater {
                                model: [1, 2, 3, 5]
                                delegate: MouseArea {
                                    id: wtChip
                                    required property int modelData
                                    implicitWidth: wtLbl.implicitWidth + 14; implicitHeight: 24
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.pushAction({ type: "wait", seconds: wtChip.modelData })
                                    Rectangle { anchors.fill: parent; radius: VoiceStyle.pillRadius(height); color: VoiceStyle.surface; border.width: 1; border.color: VoiceStyle.hairline }
                                    Text { id: wtLbl; anchors.centerIn: parent; text: `+ Wait ${wtChip.modelData}s`; color: VoiceStyle.subtext; font.family: VoiceStyle.fontMono; font.pixelSize: VoiceStyle.typeCaption }
                                }
                            }
                        }
                    }

                    // ── TAB E: Custom Shell Command ──
                    RowLayout {
                        visible: root.pickerTab === "shell"
                        Layout.fillWidth: true
                        spacing: 6
                        Rectangle {
                            Layout.fillWidth: true; implicitHeight: 30; radius: VoiceStyle.radiusButton
                            color: VoiceStyle.surface; border.width: 1; border.color: rawShIn.activeFocus ? VoiceStyle.accent : VoiceStyle.hairline
                            TextInput {
                                id: rawShIn
                                anchors.fill: parent; anchors.leftMargin: 8; anchors.rightMargin: 8
                                verticalAlignment: TextInput.AlignVCenter
                                color: VoiceStyle.text; font.family: VoiceStyle.fontMono; font.pixelSize: VoiceStyle.typeCaption; clip: true
                                Text { visible: !rawShIn.text; anchors.verticalCenter: parent.verticalCenter; text: VoiceState.tr("commands.shellPlaceholder"); color: VoiceStyle.muted; font.pixelSize: VoiceStyle.typeCaption }
                            }
                        }
                        MouseArea {
                            implicitWidth: addShLbl.implicitWidth + 16; implicitHeight: 30
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (!rawShIn.text.trim()) return
                                root.pushAction({ type: "shell", command: rawShIn.text.trim() })
                                rawShIn.text = ""
                            }
                            Rectangle { anchors.fill: parent; radius: VoiceStyle.radiusButton; color: VoiceStyle.accent }
                            Text { id: addShLbl; anchors.centerIn: parent; text: "+ " + VoiceState.tr("action.add"); color: VoiceStyle.inkOnAccent; font.pixelSize: VoiceStyle.typeCaption; font.weight: Font.Bold }
                        }
                    }
                }
            }
        }
    }
}

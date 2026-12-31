pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import qs.modules.common.widgets
import "../state"
import "../components"

// Flagship Voice Commands & Multi-Step Routines Studio:
// - Listen & trigger voice commands or multi-action routines with Mod+Alt+D
// - Visual iNiR-Settings-style Routine Builder (Apps, Web/Video/BG Audio, iNiR DND/Pomodoro/Theme/Modes, TTS, Delays)
// - 1-click starter templates + 2-click safe delete + Background Audio stop control
// - Built-in multilingual shell commands
Item {
    id: root

    property bool editing: false
    property string subTab: "routines" // routines | builtin

    readonly property bool isListening: VoiceState.recording && VoiceState.captureIntent === "command"
    readonly property bool voiceLit: root.isListening && (VoiceState.voiceActive || VoiceState.voiceHeard)

    function openNewRoutine(): void {
        editor.loadDraft({ id: "", name: "", phrase: "", aliases: "", icon: "rocket_launch", enabled: true, actions: [] })
        root.editing = true
    }

    function openTemplate(tplKey: string): void {
        if (!VoiceState.appsLoaded) VoiceState.refreshApps()
        editor.loadDraft(VoiceState.buildTemplateRoutine(tplKey))
        root.editing = true
    }

    function openEditRoutine(item: var, idx: int): void {
        editor.loadDraft(VoiceState.normalizeRoutine(item, idx))
        root.editing = true
    }

    // ── Mode A: Visual Routine Builder ──
    RoutineEditor {
        id: editor
        anchors.fill: parent
        visible: root.editing
        onCancelled: root.editing = false
        onSaved: {
            root.editing = false
            root.subTab = "routines"
        }
    }

    // ── Mode B: Commands & Routines Main View ──
    ColumnLayout {
        anchors.fill: parent
        visible: !root.editing
        spacing: 10

        // 1. Compact Listen Hero Card
        VoicePlate {
            Layout.fillWidth: true
            implicitHeight: cmdTop.implicitHeight + 20
            radius: VoiceStyle.radiusCard
            color: VoiceStyle.fill
            lit: root.isListening

            ColumnLayout {
                id: cmdTop
                anchors.fill: parent
                anchors.margins: 10
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 7
                    Text {
                        Layout.fillWidth: true
                        text: VoiceStyle.say(VoiceState.tr("commands.hint"))
                        textFormat: Text.PlainText
                        color: VoiceStyle.subtext
                        font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                        font.pixelSize: VoiceStyle.typeCaption
                        elide: Text.ElideRight
                        renderType: Text.NativeRendering
                    }

                    // Stop Background Audio pill (visible when a background mpv stream is active)
                    MouseArea {
                        visible: VoiceState.bgMediaActive
                        implicitWidth: stopBgRow.implicitWidth + 12
                        implicitHeight: 22
                        cursorShape: Qt.PointingHandCursor
                        onClicked: VoiceState.stopBgMedia()
                        Rectangle {
                            anchors.fill: parent
                            radius: VoiceStyle.pillRadius(height)
                            color: VoiceStyle.tintFill(VoiceStyle.danger)
                            border.width: 1
                            border.color: VoiceStyle.danger
                        }
                        RowLayout {
                            id: stopBgRow
                            anchors.centerIn: parent
                            spacing: 4
                            MaterialSymbol { visible: !VoiceStyle.isAnsi; text: "stop_circle"; iconSize: 13; color: VoiceStyle.danger }
                            Text {
                                text: VoiceStyle.say(VoiceState.tr("routines.stopBg"))
                                textFormat: Text.PlainText
                                color: VoiceStyle.danger
                                font.family: VoiceStyle.fontMono
                                font.pixelSize: VoiceStyle.typeCaption
                                font.weight: Font.Bold
                                renderType: Text.NativeRendering
                            }
                        }
                    }

                    Rectangle {
                        implicitWidth: hkCmd.implicitWidth + 10
                        implicitHeight: 22
                        radius: VoiceStyle.pillRadius(height)
                        color: VoiceStyle.surface
                        border.width: 1
                        border.color: VoiceStyle.hairline
                        Text {
                            id: hkCmd
                            anchors.centerIn: parent
                            text: VoiceStyle.say("Mod+Alt+D")
                            textFormat: Text.PlainText
                            color: VoiceStyle.subtext
                            font.family: VoiceStyle.fontMono
                            font.pixelSize: VoiceStyle.typeCaption
                            renderType: Text.NativeRendering
                        }
                    }

                    MouseArea {
                        implicitWidth: cmdLangLbl.implicitWidth + 12
                        implicitHeight: 22
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            const langs = ["auto", "en", "es", "fr", "de", "pt", "it", "ru", "ja", "ko", "zh"]
                            const i = langs.indexOf(VoiceState.sttLanguage)
                            VoiceState.sttLanguage = langs[(i + 1) % langs.length]
                            VoiceState.saveSettings()
                        }
                        Rectangle { anchors.fill: parent; radius: VoiceStyle.pillRadius(height); color: VoiceStyle.surface; border.width: 1; border.color: VoiceStyle.hairline }
                        Text {
                            id: cmdLangLbl
                            anchors.centerIn: parent
                            text: VoiceStyle.say(VoiceState.sttLanguage === "auto"
                                ? `AUTO (${VoiceState.commandLangCode.toUpperCase()})`
                                : VoiceState.commandLangCode.toUpperCase())
                            textFormat: Text.PlainText
                            color: VoiceStyle.accent
                            font.family: VoiceStyle.fontMono
                            font.pixelSize: VoiceStyle.typeCaption
                            font.weight: Font.Bold
                            renderType: Text.NativeRendering
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 8

                    VoiceButton {
                        Layout.preferredWidth: Math.round(196 * VoiceStyle.density)
                        implicitHeight: Math.round(34 * VoiceStyle.density)
                        emphasized: true
                        glyph: root.isListening ? "check" : "mic"
                        text: root.isListening
                            ? `${VoiceState.tr("action.stop")} (${VoiceState.fmtDuration(VoiceState.recordSec)})`
                            : VoiceState.tr("action.listenCommand")
                        onClicked: VoiceState.startCapture("command", false)
                    }

                    VoiceWaveform {
                        Layout.fillWidth: true
                        implicitHeight: 30
                        bars: VoiceState.liveBars
                        active: root.isListening
                        tint: root.voiceLit ? VoiceStyle.success : VoiceStyle.warning
                    }
                }

                Text {
                    visible: VoiceState.lastCommandLabel.length > 0
                    Layout.fillWidth: true
                    text: VoiceStyle.say(`✓ ${VoiceState.lastCommandLabel} ("${VoiceState.lastCommandSpoken}")`)
                    textFormat: Text.PlainText
                    color: VoiceStyle.success
                    font.family: VoiceStyle.fontMono
                    font.pixelSize: VoiceStyle.typeCaption
                    elide: Text.ElideRight
                    renderType: Text.NativeRendering
                }
            }
        }

        // 2. Segmented Sub-Tab Bar + "+ New Routine" Button
        RowLayout {
            Layout.fillWidth: true
            spacing: 6

            Repeater {
                model: [
                    { id: "routines", label: `${VoiceState.tr("routines.tabMy")} (${VoiceState.customCommands?.length ?? 0})`, icon: "auto_awesome" },
                    { id: "builtin",  label: VoiceState.tr("commands.builtin"), icon: "bolt" }
                ]
                delegate: VoiceButton {
                    id: stBtn
                    required property var modelData
                    compact: true
                    glyph: stBtn.modelData.icon
                    text: stBtn.modelData.label
                    selected: root.subTab === stBtn.modelData.id
                    onClicked: root.subTab = stBtn.modelData.id
                }
            }

            Item { Layout.fillWidth: true }

            VoiceButton {
                compact: true
                emphasized: true
                glyph: "add"
                text: VoiceState.tr("routines.newBtn")
                onClicked: root.openNewRoutine()
            }
        }

        // 3A. My Routines Subtab (Templates + Custom Multi-Step Routine Cards)
        ColumnLayout {
            visible: root.subTab === "routines"
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 8

            // 1-Click Starter Templates Bar
            VoicePlate {
                Layout.fillWidth: true
                implicitHeight: tplCol.implicitHeight + 16
                radius: VoiceStyle.radiusCard
                color: VoiceStyle.fill

                ColumnLayout {
                    id: tplCol
                    anchors.fill: parent
                    anchors.margins: 8
                    spacing: 6

                    Text {
                        text: VoiceStyle.say(VoiceState.tr("routines.templatesTitle"))
                        textFormat: Text.PlainText
                        color: VoiceStyle.subtext
                        font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                        font.pixelSize: VoiceStyle.typeCaption
                        font.weight: Font.Bold
                        renderType: Text.NativeRendering
                    }

                    Flow {
                        Layout.fillWidth: true
                        spacing: 6
                        Repeater {
                            model: [
                                { id: "productivity", icon: "rocket_launch",    key: "routines.tpl.productivity" },
                                { id: "study",        icon: "school",           key: "routines.tpl.study" },
                                { id: "chill",        icon: "self_improvement", key: "routines.tpl.chill" },
                                { id: "gaming",       icon: "sports_esports",   key: "routines.tpl.gaming" }
                            ]
                            delegate: MouseArea {
                                id: tplChip
                                required property var modelData
                                implicitWidth: tplRow.implicitWidth + 14
                                implicitHeight: 26
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.openTemplate(tplChip.modelData.id)
                                Rectangle {
                                    anchors.fill: parent
                                    radius: VoiceStyle.pillRadius(height)
                                    color: tplChip.containsMouse ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                    border.width: 1
                                    border.color: tplChip.containsMouse ? VoiceStyle.accent : VoiceStyle.hairline
                                }
                                RowLayout {
                                    id: tplRow
                                    anchors.centerIn: parent
                                    spacing: 5
                                    MaterialSymbol { visible: !VoiceStyle.isAnsi; text: tplChip.modelData.icon; iconSize: 13; color: VoiceStyle.accent }
                                    Text {
                                        text: VoiceStyle.say(VoiceState.tr(tplChip.modelData.key))
                                        textFormat: Text.PlainText
                                        color: tplChip.containsMouse ? VoiceStyle.accent : VoiceStyle.text
                                        font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                        font.pixelSize: VoiceStyle.typeCaption
                                        renderType: Text.NativeRendering
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // Custom Routines List
            ListView {
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                spacing: 8
                model: VoiceState.customCommands

                VoicePlate {
                    visible: (VoiceState.customCommands?.length ?? 0) === 0
                    anchors.fill: parent
                    radius: VoiceStyle.radiusCard
                    color: Qt.alpha(VoiceStyle.fill, 0.55)
                    ColumnLayout {
                        anchors.centerIn: parent
                        width: parent.width - 36
                        spacing: 6
                        MaterialSymbol { visible: !VoiceStyle.isAnsi; Layout.alignment: Qt.AlignHCenter; text: "auto_awesome"; iconSize: 26; color: VoiceStyle.muted }
                        Text {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            text: VoiceStyle.say(VoiceState.tr("routines.empty"))
                            textFormat: Text.PlainText
                            color: VoiceStyle.muted
                            font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                            font.pixelSize: VoiceStyle.typeCaption
                            renderType: Text.NativeRendering
                        }
                    }
                }

                delegate: VoicePlate {
                    id: rtnCard
                    required property var modelData
                    required property int index
                    property bool confirmDel: false
                    readonly property var norm: VoiceState.normalizeRoutine(modelData, index)

                    width: ListView.view.width
                    implicitHeight: rtnCol.implicitHeight + 20
                    radius: VoiceStyle.radiusCard
                    color: VoiceStyle.fill
                    opacity: rtnCard.norm.enabled ? 1.0 : 0.60

                    Timer {
                        id: rtnDelTimer
                        interval: 3000
                        repeat: false
                        onTriggered: rtnCard.confirmDel = false
                    }

                    ColumnLayout {
                        id: rtnCol
                        anchors.fill: parent
                        anchors.margins: 10
                        spacing: 8

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            // Routine Icon Badge
                            Rectangle {
                                implicitWidth: 32; implicitHeight: 32
                                radius: VoiceStyle.radiusButton
                                color: VoiceStyle.tintFill(VoiceStyle.accent)
                                border.width: 1
                                border.color: Qt.alpha(VoiceStyle.accent, 0.35)
                                MaterialSymbol { visible: !VoiceStyle.isAnsi; anchors.centerIn: parent; text: rtnCard.norm.icon; iconSize: 17; color: VoiceStyle.accent }
                                Text { visible: VoiceStyle.isAnsi; anchors.centerIn: parent; text: ">"; color: VoiceStyle.accent; font.family: VoiceStyle.fontMono; font.pixelSize: 12; font.weight: Font.Bold }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 6
                                    Text {
                                        Layout.fillWidth: true
                                        text: rtnCard.norm.name || rtnCard.norm.phrase
                                        textFormat: Text.PlainText
                                        color: VoiceStyle.text
                                        font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                        font.pixelSize: VoiceStyle.typeLabel
                                        font.weight: Font.Bold
                                        elide: Text.ElideRight
                                        renderType: Text.NativeRendering
                                    }
                                    Rectangle {
                                        implicitWidth: stepCntLbl.implicitWidth + 10
                                        implicitHeight: 18
                                        radius: VoiceStyle.pillRadius(height)
                                        color: VoiceStyle.surface
                                        border.width: 1
                                        border.color: VoiceStyle.hairline
                                        Text {
                                            id: stepCntLbl
                                            anchors.centerIn: parent
                                            text: VoiceState.tr("routines.stepCount", { n: rtnCard.norm.actions.length })
                                            textFormat: Text.PlainText
                                            color: VoiceStyle.muted
                                            font.family: VoiceStyle.fontMono
                                            font.pixelSize: 9
                                            renderType: Text.NativeRendering
                                        }
                                    }
                                }
                                Text {
                                    Layout.fillWidth: true
                                    text: `"${rtnCard.norm.phrase}"${rtnCard.norm.aliases ? "  ·  " + rtnCard.norm.aliases : ""}`
                                    textFormat: Text.PlainText
                                    color: VoiceStyle.accent
                                    font.family: VoiceStyle.fontMono
                                    font.pixelSize: VoiceStyle.typeCaption
                                    elide: Text.ElideRight
                                    renderType: Text.NativeRendering
                                }
                            }

                            // Signature 5-family VoiceSwitch (elastic pill / ANSi [x] [ ])
                            VoiceSwitch {
                                checked: rtnCard.norm.enabled
                                label: rtnCard.norm.name || rtnCard.norm.phrase
                                onToggled: VoiceState.toggleRoutineEnabled(rtnCard.index)
                            }

                            // Run Now button
                            MouseArea {
                                id: runBtn
                                implicitWidth: 28; implicitHeight: 28
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: VoiceState.runRoutineById(rtnCard.norm.id)
                                Rectangle {
                                    anchors.fill: parent; radius: VoiceStyle.radiusButton
                                    color: runBtn.containsMouse ? VoiceStyle.success : VoiceStyle.tintFill(VoiceStyle.success)
                                    border.width: 1; border.color: Qt.alpha(VoiceStyle.success, 0.55)
                                }
                                MaterialSymbol { visible: !VoiceStyle.isAnsi; anchors.centerIn: parent; text: "play_arrow"; iconSize: 16; fill: 1; color: runBtn.containsMouse ? VoiceStyle.inkOnAccent : VoiceStyle.success }
                                Text { visible: VoiceStyle.isAnsi; anchors.centerIn: parent; text: "|>"; color: runBtn.containsMouse ? VoiceStyle.inkOnAccent : VoiceStyle.success; font.family: VoiceStyle.fontMono; font.pixelSize: 10 }
                            }

                            // Edit button
                            MouseArea {
                                id: edBtn
                                implicitWidth: 28; implicitHeight: 28
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.openEditRoutine(rtnCard.modelData, rtnCard.index)
                                Rectangle {
                                    anchors.fill: parent; radius: VoiceStyle.radiusButton
                                    color: edBtn.containsMouse ? VoiceStyle.fillHover : VoiceStyle.surface
                                    border.width: 1; border.color: edBtn.containsMouse ? VoiceStyle.accent : VoiceStyle.hairline
                                }
                                MaterialSymbol { visible: !VoiceStyle.isAnsi; anchors.centerIn: parent; text: "edit"; iconSize: 14; color: VoiceStyle.text }
                                Text { visible: VoiceStyle.isAnsi; anchors.centerIn: parent; text: "E"; color: VoiceStyle.text; font.family: VoiceStyle.fontMono; font.pixelSize: 10 }
                            }

                            // 2-Click Safe Delete button
                            MouseArea {
                                id: delBtn
                                implicitWidth: rtnCard.confirmDel ? 46 : 28
                                implicitHeight: 28
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    if (rtnCard.confirmDel) {
                                        rtnDelTimer.stop()
                                        VoiceState.removeCustomCommand(rtnCard.index)
                                    } else {
                                        rtnCard.confirmDel = true
                                        rtnDelTimer.restart()
                                    }
                                }
                                Rectangle {
                                    anchors.fill: parent; radius: VoiceStyle.radiusButton
                                    color: rtnCard.confirmDel ? VoiceStyle.danger : (delBtn.containsMouse ? VoiceStyle.tintFill(VoiceStyle.danger) : VoiceStyle.surface)
                                    border.width: 1; border.color: rtnCard.confirmDel ? VoiceStyle.danger : VoiceStyle.hairline
                                }
                                MaterialSymbol { visible: !VoiceStyle.isAnsi && !rtnCard.confirmDel; anchors.centerIn: parent; text: "delete"; iconSize: 14; color: VoiceStyle.danger }
                                Text {
                                    visible: VoiceStyle.isAnsi || rtnCard.confirmDel
                                    anchors.centerIn: parent
                                    text: rtnCard.confirmDel ? VoiceState.tr("memos.confirmDelete") : "X"
                                    color: rtnCard.confirmDel ? VoiceStyle.inkOnAccent : VoiceStyle.danger
                                    font.family: VoiceStyle.fontMono
                                    font.pixelSize: 10
                                    font.weight: Font.Bold
                                }
                            }
                        }

                        // Step Pills Flow with subtle sequence arrow
                        Flow {
                            Layout.fillWidth: true
                            spacing: 5
                            Repeater {
                                model: rtnCard.norm.actions
                                delegate: Row {
                                    id: actStepWrap
                                    required property var modelData
                                    required property int index
                                    spacing: 4

                                    Rectangle {
                                        implicitWidth: actPillRow.implicitWidth + 12
                                        implicitHeight: 22
                                        radius: VoiceStyle.pillRadius(height)
                                        color: VoiceStyle.surface
                                        border.width: 1
                                        border.color: VoiceStyle.hairline
                                        RowLayout {
                                            id: actPillRow
                                            anchors.centerIn: parent
                                            spacing: 4
                                            MaterialSymbol {
                                                visible: !VoiceStyle.isAnsi
                                                text: VoiceState.actionIcon(actStepWrap.modelData)
                                                iconSize: 12
                                                color: VoiceStyle.accent
                                            }
                                            Text {
                                                text: VoiceState.actionSummary(actStepWrap.modelData)
                                                textFormat: Text.PlainText
                                                color: VoiceStyle.subtext
                                                font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                                                font.pixelSize: Math.max(10, VoiceStyle.typeCaption - 1)
                                                renderType: Text.NativeRendering
                                            }
                                        }
                                    }

                                    Text {
                                        visible: actStepWrap.index < rtnCard.norm.actions.length - 1
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "›"
                                        color: VoiceStyle.muted
                                        font.pixelSize: 12
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 3B. Built-in Multilingual Commands Subtab
        VoicePlate {
            visible: root.subTab === "builtin"
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: VoiceStyle.radiusCard
            color: VoiceStyle.fill

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: 10
                spacing: 8

                RowLayout {
                    Layout.fillWidth: true
                    Text {
                        text: VoiceStyle.say(VoiceState.tr("commands.builtin"))
                        textFormat: Text.PlainText
                        color: VoiceStyle.text
                        font.family: VoiceStyle.isAnsi ? VoiceStyle.fontMono : VoiceStyle.fontMain
                        font.pixelSize: VoiceStyle.typeMeta
                        font.weight: Font.Bold
                        renderType: Text.NativeRendering
                    }
                    Item { Layout.fillWidth: true }
                    Text {
                        text: VoiceStyle.say(VoiceState.tr("commands.tapHint"))
                        textFormat: Text.PlainText
                        color: VoiceStyle.muted
                        font.pixelSize: VoiceStyle.typeCaption
                        renderType: Text.NativeRendering
                    }
                }

                Flickable {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentWidth: width
                    contentHeight: builtinFlow.implicitHeight
                    clip: true

                    Flow {
                        id: builtinFlow
                        width: parent.width
                        spacing: 6

                        Repeater {
                            model: VoiceState.builtinCommandChips
                            delegate: MouseArea {
                                id: cmdChip
                                required property string modelData
                                implicitWidth: chipTxt.implicitWidth + 16
                                implicitHeight: 28
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: VoiceState.runVoiceCommand(cmdChip.modelData)
                                Rectangle {
                                    anchors.fill: parent
                                    radius: VoiceStyle.pillRadius(height)
                                    color: cmdChip.containsMouse ? VoiceStyle.tintFill(VoiceStyle.accent) : VoiceStyle.surface
                                    border.width: 1
                                    border.color: cmdChip.containsMouse ? VoiceStyle.accent : VoiceStyle.hairline
                                }
                                Text {
                                    id: chipTxt
                                    anchors.centerIn: parent
                                    text: VoiceStyle.say(`"${cmdChip.modelData}"`)
                                    textFormat: Text.PlainText
                                    color: cmdChip.containsMouse ? VoiceStyle.accent : VoiceStyle.text
                                    font.family: VoiceStyle.fontMono
                                    font.pixelSize: VoiceStyle.typeCaption
                                    renderType: Text.NativeRendering
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

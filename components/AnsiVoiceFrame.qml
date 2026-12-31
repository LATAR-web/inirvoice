pragma ComponentBehavior: Bound

import QtQuick
import qs.modules.common
import qs.modules.common.functions
import "../state"

// Authentic ANSi terminal box frame for iNiRVoice: ground-masked title, status, and footer
// breaking the border line, honoring ansi.look.frame / stroke / title / titleAlign / letterCase.
Item {
    id: root

    property string title: ""
    property bool rawTitle: false
    property string status: ""
    property string footer: ""
    property bool ground: false
    property color groundColor: VoiceStyle.surface
    property bool focused: false
    property color lineColor: root.focused ? VoiceStyle.accent : VoiceStyle.border
    property color titleColor: root.focused ? VoiceStyle.accent : VoiceStyle.subtext
    property int padX: 12
    property int padY: 6
    default property alias content: body.data

    readonly property string frameStyle: String(Config.options?.ansi?.look?.frame ?? "round")
    readonly property bool hasBorder: root.frameStyle !== "none"
    readonly property string labelStyle: String(Config.options?.ansi?.look?.title ?? "line")
    readonly property string labelAlign: String(Config.options?.ansi?.look?.titleAlign ?? "left")
    readonly property int baseStroke: Math.max(1, Math.min(4, Math.round(Number(Config.options?.ansi?.look?.stroke ?? 0)) || 1))
    readonly property int strokePx: root.frameStyle === "block" ? Math.max(3, root.baseStroke + 2)
        : root.frameStyle === "heavy" ? Math.max(2, root.baseStroke + 1)
        : root.baseStroke
    readonly property int cornerPx: root.frameStyle === "round" ? Math.min(VoiceStyle.radiusCard, 8) : 0
    readonly property int headerRowH: Math.max(16, Math.round(VoiceStyle.typeCaption * 1.45))
    readonly property int topInset: (root.hasBorder || root.title.length > 0 || root.status.length > 0 ? root.headerRowH : 0) + root.padY
    readonly property int bottomInset: (root.footer.length > 0 ? root.headerRowH : (root.hasBorder ? 6 : 0)) + root.padY
    readonly property color maskBg: root.ground ? Qt.alpha(root.groundColor, 1.0) : Qt.alpha(VoiceStyle.bodySurface, 1.0)
    readonly property color inverseFg: ColorUtils.contrastRatio(root.maskBg, root.lineColor) >= ColorUtils.contrastRatio(root.titleColor, root.lineColor)
        ? root.maskBg : root.titleColor

    implicitHeight: Math.max(root.topInset + root.bottomInset + 8, body.childrenRect.height + root.topInset + root.bottomInset)

    function formatLabel(raw: string, strong: bool): string {
        if (raw.length === 0) return ""
        const text = root.rawTitle && strong ? raw : VoiceStyle.say(raw)
        if (root.labelStyle === "bracket") return `[ ${text} ]`
        if (root.labelStyle === "tab") return `│ ${text} │`
        return ` ${text} `
    }

    Rectangle {
        anchors.fill: parent
        anchors.topMargin: root.hasBorder ? Math.floor(root.headerRowH / 2) : 0
        anchors.bottomMargin: root.footer.length > 0 ? Math.floor(root.headerRowH / 2) : 0
        visible: root.ground
        radius: root.cornerPx
        color: root.groundColor
    }

    Rectangle {
        anchors.fill: parent
        anchors.topMargin: Math.floor(root.headerRowH / 2)
        anchors.bottomMargin: root.footer.length > 0 ? Math.floor(root.headerRowH / 2) : 0
        visible: root.hasBorder
        color: "transparent"
        radius: root.cornerPx
        border.width: root.strokePx
        border.color: root.lineColor

        Rectangle {
            anchors.fill: parent
            anchors.margins: root.strokePx + 2
            visible: root.frameStyle === "double"
            color: "transparent"
            border.width: 1
            border.color: root.lineColor
        }
    }

    Rectangle {
        id: titleChip
        readonly property bool inv: root.labelStyle === "inverse"
        visible: root.title.length > 0
        y: 0
        x: root.labelAlign === "center"
            ? Math.round((root.width - width) / 2)
            : root.labelAlign === "right"
                ? Math.max(8, root.width - width - 10)
                : 10
        width: Math.min(Math.max(0, root.width - 20), titleTxt.implicitWidth + 6)
        height: root.headerRowH
        color: inv ? root.lineColor : root.maskBg

        Text {
            id: titleTxt
            anchors.centerIn: parent
            width: parent.width - 4
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: root.formatLabel(root.title, true)
            textFormat: Text.PlainText
            color: titleChip.inv ? root.inverseFg : root.titleColor
            font.family: VoiceStyle.fontMono
            font.pixelSize: VoiceStyle.typeCaption
            font.weight: Font.Bold
            renderType: Text.NativeRendering
        }
    }

    Rectangle {
        id: statusChip
        readonly property real availW: Math.max(0, root.width - 24 - (titleChip.visible ? titleChip.width + 8 : 0))
        visible: root.status.length > 0 && statusChip.availW > 24
        y: 0
        x: root.labelAlign === "right" ? 10 : Math.max(10, root.width - width - 10)
        width: Math.min(statusChip.availW, statusTxt.implicitWidth + 6)
        height: root.headerRowH
        color: root.maskBg

        Text {
            id: statusTxt
            anchors.centerIn: parent
            width: parent.width - 4
            horizontalAlignment: Text.AlignHCenter
            elide: Text.ElideRight
            text: root.formatLabel(root.status, false)
            textFormat: Text.PlainText
            color: VoiceStyle.subtext
            font.family: VoiceStyle.fontMono
            font.pixelSize: VoiceStyle.typeCaption
            renderType: Text.NativeRendering
        }
    }

    Rectangle {
        visible: root.footer.length > 0
        y: Math.max(0, root.height - root.headerRowH)
        x: 10
        width: Math.min(Math.max(0, root.width - 20), footerTxt.implicitWidth + 8)
        height: root.headerRowH
        color: root.maskBg

        Text {
            id: footerTxt
            anchors.centerIn: parent
            width: parent.width - 4
            elide: Text.ElideRight
            text: ` ${VoiceStyle.say(root.footer)} `
            textFormat: Text.PlainText
            color: VoiceStyle.muted
            font.family: VoiceStyle.fontMono
            font.pixelSize: VoiceStyle.typeCaption
            renderType: Text.NativeRendering
        }
    }

    Item {
        id: body
        anchors.fill: parent
        anchors.leftMargin: root.padX
        anchors.rightMargin: root.padX
        anchors.topMargin: root.topInset
        anchors.bottomMargin: root.bottomInset
    }
}

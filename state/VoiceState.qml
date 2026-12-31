pragma Singleton
pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import qs
import qs.modules.common
import qs.services
import qs.services.deferred

// Central state & backend bridge for iNiRVoice:
// Hybrid STT (local Whisper + Groq/Gemini/OpenAI reusing iNiR Keyring), live audio levels,
// Voice Memos library & playback, bilingual ES/EN voice commands, and TTS (Piper/Edge/espeak).
Singleton {
    id: root

    // UI state
    property bool open: false
    property bool windowed: false
    property bool pinned: false
    property bool hudVisible: false
    property string activeTab: "dictate" // dictate | memos | commands | speak | settings
    property string panelPosition: "auto" // auto | center | top | bottom | left | right | top-left | top-right | bottom-left | bottom-right
    property bool autoHud: true
    property bool autoStopSilence: false
    property bool memoAutoTranscribe: true
    property string memoExportFormat: "ogg" // ogg | mp3 | wav
    property real memoPlaySpeed: 1.0 // 1.0 | 1.25 | 1.5 | 2.0
    property bool barIndicatorEnabled: false
    property string barIndicatorPosition: "top-right"
    readonly property int panelTargetWidth: 820

    // Capture & activity state
    property string phase: "idle" // idle | recording | transcribing | speaking | executing | downloading
    property string captureIntent: "dictate" // dictate | memo | command
    property real liveRms: 0
    property real livePeak: 0
    property real recordSec: 0
    property bool voiceHeard: false
    readonly property bool voiceActive: root.recording && (root.liveRms >= 0.045 || root.livePeak >= 0.09)
    readonly property bool sttReady: root.probeInfo.localSttReady
        || root.effGroqKey.length > 0
        || root.effGeminiKey.length > 0
        || root.effOpenaiKey.length > 0
    property var liveBars: [0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06,0.06]
    property string statusBanner: ""
    property bool statusIsError: false

    // Settings (persisted to ~/.config/inir/plugins/inirvoice.json)
    property string sttProvider: "auto" // auto | local | groq | gemini | openai
    property string localModel: "" // empty = first installed local Whisper model
    property string sttLanguage: "auto" // auto | es | en | fr | de | pt | ja
    property string micSource: "auto" // auto (smart Bluetooth-safe) or specific PipeWire/PA source name
    property string outputMode: "type" // type | copy | both
    property string ttsEngine: "auto" // auto | piper | edge | espeak
    property real ttsSpeed: 1.0
    property string ttsVoice: ""
    property string customGroqKey: ""
    property string customGeminiKey: ""
    property string customOpenaiKey: ""
    property var customCommands: []

    // Data & results
    property var probeInfo: ({
        recorders: [],
        players: [],
        typers: [],
        hasClipboard: false,
        hasFfmpeg: false,
        whisperBin: "",
        fasterWhisper: false,
        localSttReady: false,
        localModels: [],
        modelCatalog: [],
        ttsEngines: [],
        piperVoices: []
    })
    property string lastTranscript: ""
    property var recentDictations: []
    property var memos: []
    property var memosStats: ({ count: 0, totalDuration: 0, totalMb: 0, pinnedCount: 0, transcribedCount: 0 })
    property string memoSearch: ""
    property string memoFilter: "all" // all | pinned | transcribed
    property string playingMemoId: ""
    property string playingMemoPath: ""
    property real playPosSec: 0
    property real playDurationSec: 0
    property string transcribingMemoId: ""

    readonly property var filteredMemos: {
        const list = root.memos || []
        const q = root.memoSearch.trim().toLowerCase()
        const flt = root.memoFilter
        return list.filter(m => {
            if (flt === "pinned" && !m.pinned) return false
            if (flt === "transcribed" && !(m.transcript && m.transcript.trim().length > 0)) return false
            if (q.length > 0) {
                const hay = `${m.title || ""} ${m.transcript || ""} ${m.tag || ""} ${m.createdAt || ""}`.toLowerCase()
                if (hay.indexOf(q) < 0) return false
            }
            return true
        })
    }
    property string lastCommandLabel: ""
    property string lastCommandSpoken: ""
    property string downloadingModelId: ""
    property int downloadPct: 0
    property real downloadMb: 0
    property real downloadTotalMb: 0
    property int downloadSpeedKbs: 0
    property string downloadStage: ""
    property string speakDraft: ""

    readonly property string effectiveLocalModel: {
        const list = root.probeInfo.localModels || []
        if (root.localModel && list.some(m => m.name === root.localModel)) return root.localModel
        return list.length > 0 ? String(list[0].name || "") : ""
    }

    readonly property bool busy: root.phase !== "idle"
    readonly property bool isDownloading: root.downloadingModelId.length > 0 || runtimeSetupProc.running
    readonly property bool recording: root.phase === "recording"
    readonly property string backendScript: Plugins.path("inirvoice", "scripts/voice_backend.py")
    readonly property string choicesScript: Plugins.path("inirvoice", "choices.sh")
    readonly property string configPath: `${Directories.configPath}/inir/plugins/inirvoice.json`

    // Effective API keys (custom override -> iNiR Keyring fallback)
    readonly property string effGroqKey: root.customGroqKey.trim().length > 0
        ? root.customGroqKey.trim()
        : String(KeyringStorage.keyringData?.apiKeys?.groq ?? "").trim()
    readonly property string effGeminiKey: root.customGeminiKey.trim().length > 0
        ? root.customGeminiKey.trim()
        : String(KeyringStorage.keyringData?.apiKeys?.gemini ?? "").trim()
    readonly property string effOpenaiKey: root.customOpenaiKey.trim().length > 0
        ? root.customOpenaiKey.trim()
        : String(KeyringStorage.keyringData?.apiKeys?.openai ?? "").trim()

    readonly property string resolvedSttLabel: {
        const p = root.sttProvider
        if (p === "local") return root.probeInfo.localSttReady ? "Whisper Local" : "Local (not ready)"
        if (p === "groq") return root.effGroqKey ? "Groq Whisper" : "Groq (no key)"
        if (p === "gemini") return root.effGeminiKey ? "Gemini Flash" : "Gemini (no key)"
        if (p === "openai") return root.effOpenaiKey ? "OpenAI STT" : "OpenAI (no key)"
        if (root.probeInfo.localSttReady) return "Auto · Local"
        if (root.effGroqKey) return "Auto · Groq"
        if (root.effGeminiKey) return "Auto · Gemini"
        if (root.effOpenaiKey) return "Auto · OpenAI"
        return "Not configured"
    }

    // Translations & Locale-adaptive command language (follows iNiR / PC locale, or sttLanguage override!)
    property var _dictEn: ({})
    property var _dictEs: ({})
    readonly property string systemLangCode: {
        const ui = String(Translation.languageCode ?? "").trim()
        const os = String(Qt.locale().name ?? "").trim()
        const raw = (ui.length > 0 && ui.toLowerCase() !== "auto") ? ui : (os.length > 0 ? os : "en_US")
        return raw.split("_")[0].split("-")[0].toLowerCase()
    }
    readonly property string commandLangCode: (root.sttLanguage && root.sttLanguage !== "auto")
        ? root.sttLanguage.toLowerCase()
        : root.systemLangCode
    readonly property bool useSpanish: root.systemLangCode === "es"

    readonly property var builtinCommandChips: {
        switch (root.commandLangCode) {
        case "es": return ["cambia a ansi", "cambia a iris", "siguiente familia", "sube volumen", "baja volumen", "silencia", "pausa", "silenciar notificaciones", "iniciar pomodoro", "modo oscuro", "modo juego", "panel izquierdo", "vista general", "captura de pantalla"]
        case "fr": return ["passe à ansi", "passe à iris", "famille suivante", "monte le volume", "baisse le volume", "muet", "pause", "ne pas déranger", "pomodoro", "mode sombre", "panneau gauche", "aperçu", "capture d'écran"]
        case "de": return ["wechsel zu ansi", "wechsel zu iris", "nächste familie", "lauter", "leiser", "stumm", "pause", "nicht stören", "pomodoro", "dunkelmodus", "linke leiste", "übersicht", "bildschirmfoto"]
        case "pt": return ["muda para ansi", "muda para iris", "próxima família", "aumenta volume", "abaixa volume", "silenciar", "pausar", "não perturbe", "pomodoro", "modo escuro", "painel esquerdo", "visão geral", "captura de tela"]
        case "it": return ["passa a ansi", "passa a iris", "prossima famiglia", "alza volume", "abbassa volume", "muto", "pausa", "pomodoro", "barra sinistra", "panoramica", "screenshot"]
        case "ru": return ["включи ansi", "включи iris", "следующая тема", "громче", "тише", "без звука", "пауза", "левая панель", "обзор", "скриншот"]
        case "ja": return ["ansiにして", "irisにして", "次のテーマ", "音量上げて", "音量下げて", "ミュート", "一時停止", "左サイドバー", "オーバービュー", "スクリーンショット"]
        case "ko": return ["ansi로", "iris로", "다음 테마", "볼륨 올려", "볼륨 내려", "음소거", "일시정지", "왼쪽 패널", "개요", "스크린샷"]
        case "zh": return ["切换到ansi", "切换到iris", "下一个主题", "调高音量", "调低音量", "静音", "暂停", "左侧栏", "概览", "截图"]
        default:   return ["switch to ansi", "switch to iris", "next family", "volume up", "volume down", "mute", "pause music", "do not disturb", "start pomodoro", "dark mode", "game mode", "left sidebar", "overview", "screenshot"]
        }
    }

    // Installed desktop apps catalog + machine-detected defaults (auto-loaded once at startup)
    property var installedApps: []
    property var detectedDefaults: ({})
    property var installedPlugins: []
    property bool appsLoaded: false
    Process {
        id: appsProc
        running: true
        command: ["python3", "-B", root.backendScript, "apps"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const res = JSON.parse(String(this.text || "{}"))
                    if (res.ok && Array.isArray(res.apps)) {
                        root.installedApps = res.apps
                        root.detectedDefaults = res.detectedDefaults || ({})
                        root.installedPlugins = Array.isArray(res.installedPlugins) ? res.installedPlugins : []
                        root.appsLoaded = true
                    }
                } catch (e) {}
            }
        }
    }

    function refreshApps(): void {
        if (!appsProc.running) appsProc.running = true
    }

    // Compact list of detected real default apps on THIS PC (never shows missing apps!)
    readonly property var detectedDefaultChips: {
        const d = root.detectedDefaults || ({})
        const out = []
        const roles = [
            { key: "browser",  icon: "public" },
            { key: "notes",    icon: "edit_note" },
            { key: "terminal", icon: "terminal" },
            { key: "files",    icon: "folder" },
            { key: "music",    icon: "music_note" },
            { key: "chat",     icon: "forum" },
            { key: "gaming",   icon: "sports_esports" }
        ]
        for (let i = 0; i < roles.length; i++) {
            const app = d[roles[i].key]
            if (app && app.name && app.exec) {
                out.push({
                    role: roles[i].key,
                    icon: roles[i].icon,
                    name: app.name,
                    exec: app.exec,
                    desktopId: app.desktopId || "",
                    terminal: Boolean(app.terminal)
                })
            }
        }
        return out
    }

    // Curated iNiR Shell & System Actions for the visual Routine Builder menu
    readonly property var shellActionCatalog: [
        // Focus & Notifications
        { id: "dnd_toggle",       cat: "focus", icon: "notifications_off", en: "Silence Notifications (DND)", es: "Silenciar notificaciones (No molestar)" },
        { id: "notif_clear",      cat: "focus", icon: "clear_all",         en: "Clear All Notifications",     es: "Limpiar notificaciones" },
        { id: "pomodoro_toggle",  cat: "focus", icon: "timer",             en: "Start / Pause Pomodoro",      es: "Iniciar / Pausar Pomodoro" },
        { id: "countdown_25m",    cat: "focus", icon: "hourglass_top",     en: "Countdown 25 min",            es: "Temporizador 25 min" },
        { id: "countdown_15m",    cat: "focus", icon: "hourglass_top",     en: "Countdown 15 min",            es: "Temporizador 15 min" },
        { id: "countdown_5m",     cat: "focus", icon: "hourglass_top",     en: "Countdown 5 min (Break)",     es: "Temporizador 5 min (Descanso)" },
        { id: "stopwatch_toggle", cat: "focus", icon: "av_timer",          en: "Toggle Stopwatch",            es: "Iniciar / Pausar Cronómetro" },
        { id: "timer_stop",       cat: "focus", icon: "timer_off",         en: "Stop All Timers",             es: "Detener temporizadores" },
        // Appearance & Modes
        { id: "theme_dark",       cat: "shell", icon: "dark_mode",         en: "Dark Mode",                   es: "Modo oscuro" },
        { id: "theme_light",      cat: "shell", icon: "light_mode",        en: "Light Mode",                  es: "Modo claro" },
        { id: "theme_toggle",     cat: "shell", icon: "contrast",          en: "Toggle Dark / Light",         es: "Alternar oscuro / claro" },
        { id: "gamemode_on",      cat: "shell", icon: "sports_esports",    en: "Enable Game Mode",            es: "Activar Modo Juego" },
        { id: "gamemode_off",     cat: "shell", icon: "sports_esports",    en: "Disable Game Mode",           es: "Desactivar Modo Juego" },
        { id: "family_ii",        cat: "shell", icon: "palette",           en: "Family → Material ii",        es: "Familia → Material ii" },
        { id: "family_ansi",      cat: "shell", icon: "terminal",          en: "Family → ANSi",               es: "Familia → ANSi" },
        { id: "family_iris",      cat: "shell", icon: "blur_on",           en: "Family → iRiS",               es: "Familia → iRiS" },
        { id: "family_waffle",    cat: "shell", icon: "grid_view",         en: "Family → Waffle",             es: "Familia → Waffle" },
        { id: "family_nihil",     cat: "shell", icon: "layers",            en: "Family → NiHiL",              es: "Familia → NiHiL" },
        // Audio, Media & Brightness
        { id: "vol_mute",         cat: "media", icon: "volume_off",        en: "Toggle Volume Mute",          es: "Silenciar / Activar audio" },
        { id: "vol_30",           cat: "media", icon: "volume_down",       en: "Set Volume 30%",              es: "Volumen al 30%" },
        { id: "vol_50",           cat: "media", icon: "volume_down",       en: "Set Volume 50%",              es: "Volumen al 50%" },
        { id: "vol_80",           cat: "media", icon: "volume_up",         en: "Set Volume 80%",              es: "Volumen al 80%" },
        { id: "mic_mute",         cat: "media", icon: "mic_off",           en: "Toggle Mic Mute",             es: "Silenciar micrófono" },
        { id: "media_playpause",  cat: "media", icon: "play_arrow",        en: "Media Play / Pause",          es: "Música Reproducir / Pausa" },
        { id: "media_next",       cat: "media", icon: "skip_next",         en: "Next Track",                  es: "Siguiente canción" },
        { id: "ytmusic_play",     cat: "media", icon: "music_note",        en: "YtMusic Play / Pause",        es: "YtMusic Reproducir / Pausa" },
        { id: "ytmusic_stop",     cat: "media", icon: "music_off",         en: "YtMusic Stop",                es: "Detener YtMusic" },
        { id: "stop_bg_media",    cat: "media", icon: "stop_circle",       en: "Stop Background Stream",      es: "Detener música de fondo" },
        { id: "bright_30",        cat: "media", icon: "brightness_low",    en: "Brightness 30%",              es: "Brillo al 30%" },
        { id: "bright_70",        cat: "media", icon: "brightness_medium", en: "Brightness 70%",              es: "Brillo al 70%" },
        { id: "bright_100",       cat: "media", icon: "brightness_high",   en: "Brightness 100%",             es: "Brillo al 100%" },
        // Panels & Tools
        { id: "overview",         cat: "tools", icon: "view_carousel",     en: "Toggle Overview",             es: "Vista general" },
        { id: "sidebar_left",     cat: "tools", icon: "dock_to_right",     en: "Toggle Left Sidebar",         es: "Panel izquierdo" },
        { id: "sidebar_right",    cat: "tools", icon: "dock_to_left",      en: "Toggle Right Sidebar",        es: "Panel derecho" },
        { id: "clipboard",        cat: "tools", icon: "content_paste",     en: "Clipboard History",           es: "Historial del portapapeles" },
        { id: "screenshot",       cat: "tools", icon: "screenshot_region", en: "Region Screenshot",           es: "Captura de pantalla" },
        { id: "record_toggle",    cat: "tools", icon: "screen_record",     en: "Toggle Screen Record",        es: "Grabar pantalla" },
        { id: "color_picker",     cat: "tools", icon: "colorize",          en: "Color Picker",                es: "Selector de color" },
        { id: "wallpaper_picker", cat: "tools", icon: "wallpaper",         en: "Wallpaper Selector",          es: "Selector de fondos" },
        { id: "lock",             cat: "tools", icon: "lock",              en: "Lock Screen",                 es: "Bloquear pantalla" },
        { id: "open_calendar",    cat: "tools", icon: "calendar_month",    en: "Toggle iNiRCalendar",         es: "Abrir iNiRCalendar", plugin: "inircalendar" },
        { id: "open_print",       cat: "tools", icon: "print",             en: "Toggle iNiRPrint",            es: "Abrir iNiRPrint",    plugin: "inirprint" },
        { id: "open_connect",     cat: "tools", icon: "smartphone",        en: "Toggle iNiRConnect",          es: "Abrir iNiRConnect",  plugin: "inirconnect" }
    ]

    // Filtered catalog: hides optional companion plugin actions when those plugins aren't installed
    readonly property var availableShellActions: {
        const plugs = root.installedPlugins || []
        return (root.shellActionCatalog || []).filter(a => !a.plugin || plugs.indexOf(a.plugin) >= 0)
    }

    readonly property var webPresets: [
        { title: "Lofi Girl Live",      url: "https://www.youtube.com/@LofiGirl/live",      icon: "headphones",    media: true },
        { title: "Lofi Streams",        url: "https://www.youtube.com/@LofiGirl/streams",   icon: "radio",         media: false },
        { title: "YouTube Music",       url: "https://music.youtube.com",                   icon: "music_note",    media: false },
        { title: "Spotify Web",         url: "https://open.spotify.com",                    icon: "graphic_eq",    media: false },
        { title: "YouTube",             url: "https://www.youtube.com",                     icon: "smart_display", media: false },
        { title: "GitHub",              url: "https://github.com",                          icon: "code",          media: false },
        { title: "ChatGPT",             url: "https://chatgpt.com",                         icon: "auto_awesome",  media: false },
        { title: "Notion",              url: "https://www.notion.so",                       icon: "description",   media: false },
        { title: "Google Calendar",     url: "https://calendar.google.com",                 icon: "event",         media: false },
        { title: "Gmail",               url: "https://mail.google.com",                     icon: "mail",          media: false }
    ]

    signal phraseDictated(string text)
    property bool bgMediaActive: false

    function shellActionLabel(actionId: string): string {
        for (let i = 0; i < root.shellActionCatalog.length; i++) {
            const it = root.shellActionCatalog[i]
            if (it.id === actionId) return root.useSpanish ? it.es : it.en
        }
        return actionId
    }

    function shellActionIcon(actionId: string): string {
        for (let i = 0; i < root.shellActionCatalog.length; i++) {
            if (root.shellActionCatalog[i].id === actionId) return root.shellActionCatalog[i].icon
        }
        return "bolt"
    }

    function actionIcon(act: var): string {
        if (!act) return "bolt"
        const t = String(act.type || "")
        if (t === "app") return "apps"
        if (t === "url") return "public"
        if (t === "media_audio") return "headphones"
        if (t === "media_video") return "smart_display"
        if (t === "shell_action") return root.shellActionIcon(String(act.actionId || ""))
        if (t === "timer") return "timer"
        if (t === "volume") return "volume_up"
        if (t === "speak") return "record_voice_over"
        if (t === "notify") return "notifications"
        if (t === "wait") return "schedule"
        return "terminal"
    }

    function actionSummary(act: var): string {
        if (!act) return ""
        const t = String(act.type || "")
        if (t === "app") return String(act.name || act.exec || "App")
        if (t === "url") return String(act.title || act.url || "Web")
        if (t === "media_audio") return `BG · ${String(act.title || act.url || "Audio")}`
        if (t === "media_video") return `Video · ${String(act.title || act.url || "Video")}`
        if (t === "shell_action") return root.shellActionLabel(String(act.actionId || ""))
        if (t === "timer") return `${act.minutes || 25} min`
        if (t === "volume") return `Vol ${act.percent || 50}%`
        if (t === "speak") return `"${String(act.text || "").slice(0, 32)}"`
        if (t === "notify") return String(act.title || act.text || "Notice")
        if (t === "wait") return `${act.seconds || 1}s`
        return String(act.command || "")
    }

    function normalizeRoutine(item: var, idx: int): var {
        if (!item) return { id: `rtn-${idx}`, name: "", phrase: "", aliases: "", icon: "bolt", enabled: true, actions: [] }
        const acts = Array.isArray(item.actions) && item.actions.length > 0
            ? item.actions
            : (item.command ? [{ type: "shell", command: String(item.command) }] : [])
        return {
            id: String(item.id || `rtn-legacy-${idx}`),
            name: String(item.name || item.phrase || ""),
            phrase: String(item.phrase || ""),
            aliases: String(item.aliases || ""),
            icon: String(item.icon || "bolt"),
            enabled: item.enabled !== false,
            actions: acts
        }
    }

    function buildTemplateRoutine(templateKey: string): var {
        const es = root.useSpanish
        const d = root.detectedDefaults || ({})
        const appStep = appObj => ({
            type: "app",
            name: appObj.name,
            exec: appObj.exec,
            desktopId: appObj.desktopId || "",
            terminal: Boolean(appObj.terminal)
        })

        if (templateKey === "productivity") {
            const acts = [
                { type: "shell_action", actionId: "dnd_toggle" }
            ]
            // Only add a notes/editor app if one is ACTUALLY installed on this PC
            if (d.notes) acts.push(appStep(d.notes))
            acts.push(
                { type: "url", title: "Lofi Girl Live", url: "https://www.youtube.com/@LofiGirl/live" },
                { type: "shell_action", actionId: "pomodoro_toggle" },
                { type: "speak", text: es ? "Modo productividad activado" : "Productivity mode enabled" }
            )
            return {
                id: "",
                name: es ? "Modo Productividad" : "Productivity Mode",
                phrase: es ? "modo productividad" : "productivity mode",
                aliases: es ? "activar productividad, modo enfoque" : "focus mode, work mode",
                icon: "rocket_launch",
                enabled: true,
                actions: acts
            }
        }
        if (templateKey === "study") {
            const acts = [
                { type: "shell_action", actionId: "dnd_toggle" },
                { type: "shell_action", actionId: "theme_dark" }
            ]
            // Uses the user's real default browser (Firefox, Brave, Zen, Chromium...) if detected
            if (d.browser) acts.push(appStep(d.browser))
            else acts.push({ type: "url", title: "Notion", url: "https://www.notion.so" })
            acts.push(
                { type: "timer", minutes: 25 },
                { type: "notify", title: es ? "Sesión de estudio" : "Study Session", text: es ? "25 minutos de enfoque iniciados" : "25-minute focus timer started" }
            )
            return {
                id: "",
                name: es ? "Modo Estudio" : "Study Mode",
                phrase: es ? "modo estudio" : "study mode",
                aliases: es ? "hora de estudiar, estudiar" : "time to study, study session",
                icon: "school",
                enabled: true,
                actions: acts
            }
        }
        if (templateKey === "chill") {
            const acts = [
                { type: "shell_action", actionId: "dnd_toggle" },
                { type: "shell_action", actionId: "vol_50" }
            ]
            // Uses installed native music app (Spotify, Amberol, etc.) if present; else YouTube Music in default browser
            if (d.music) acts.push(appStep(d.music))
            else acts.push({ type: "url", title: "YouTube Music", url: "https://music.youtube.com" })
            acts.push({ type: "shell_action", actionId: "countdown_5m" })
            return {
                id: "",
                name: es ? "Modo Descanso" : "Chill Mode",
                phrase: es ? "modo descanso" : "chill mode",
                aliases: es ? "descansar, modo relax" : "relax mode, break time",
                icon: "self_improvement",
                enabled: true,
                actions: acts
            }
        }
        // gaming — ONLY includes game launcher / chat app if ACTUALLY installed on this PC!
        const gActs = [
            { type: "shell_action", actionId: "dnd_toggle" },
            { type: "shell_action", actionId: "gamemode_on" },
            { type: "shell_action", actionId: "vol_80" }
        ]
        if (d.gaming) gActs.push(appStep(d.gaming))
        if (d.chat) gActs.push(appStep(d.chat))
        return {
            id: "",
            name: es ? "Modo Gaming" : "Gaming Mode",
            phrase: es ? "modo gaming" : "gaming mode",
            aliases: es ? "hora de jugar, modo juegos" : "game time, play games",
            icon: "sports_esports",
            enabled: true,
            actions: gActs
        }
    }

    function tr(key: string, vars: var): string {
        let s = (root.useSpanish ? root._dictEs[key] : root._dictEn[key])
            ?? root._dictEn[key]
            ?? key
        if (vars) {
            for (const k in vars) s = s.replace(`{${k}}`, String(vars[k]))
        }
        return s
    }

    FileView {
        id: enFile
        path: Plugins.path("inirvoice", "translations/en_US.json")
        watchChanges: false
        onLoaded: { try { root._dictEn = JSON.parse(enFile.text() || "{}") } catch (e) {} }
    }
    FileView {
        id: esFile
        path: Plugins.path("inirvoice", "translations/es_419.json")
        watchChanges: false
        onLoaded: { try { root._dictEs = JSON.parse(esFile.text() || "{}") } catch (e) {} }
    }

    // Config loader (safe shell check so missing file never triggers FileView warnings)
    Process {
        id: cfgLoadProc
        running: true
        command: ["sh", "-c", `[ -f "${root.configPath}" ] && cat "${root.configPath}" || true`]
        stdout: StdioCollector {
            onStreamFinished: {
                const raw = String(this.text || "").trim()
                if (!raw) return
                try {
                    const c = JSON.parse(raw)
                    if (c.sttProvider) root.sttProvider = String(c.sttProvider)
                    if (c.localModel !== undefined) root.localModel = String(c.localModel)
                    if (c.sttLanguage) root.sttLanguage = String(c.sttLanguage)
                    if (c.micSource) root.micSource = String(c.micSource)
                    if (c.outputMode) root.outputMode = String(c.outputMode)
                    if (c.ttsEngine) root.ttsEngine = String(c.ttsEngine)
                    if (c.ttsSpeed !== undefined) root.ttsSpeed = Number(c.ttsSpeed) || 1.0
                    if (c.ttsVoice !== undefined) root.ttsVoice = String(c.ttsVoice)
                    if (c.panelPosition) root.panelPosition = String(c.panelPosition)
                    if (c.autoHud !== undefined) root.autoHud = Boolean(c.autoHud)
                    if (c.autoStopSilence !== undefined) root.autoStopSilence = Boolean(c.autoStopSilence)
                    if (c.memoAutoTranscribe !== undefined) root.memoAutoTranscribe = Boolean(c.memoAutoTranscribe)
                    if (c.memoExportFormat) root.memoExportFormat = String(c.memoExportFormat)
                    if (c.memoPlaySpeed !== undefined) root.memoPlaySpeed = Number(c.memoPlaySpeed) || 1.0
                    if (c.barIndicatorEnabled !== undefined) root.barIndicatorEnabled = Boolean(c.barIndicatorEnabled)
                    if (c.barIndicatorPosition) root.barIndicatorPosition = String(c.barIndicatorPosition)
                    if (c.customGroqKey !== undefined) root.customGroqKey = String(c.customGroqKey)
                    if (c.customGeminiKey !== undefined) root.customGeminiKey = String(c.customGeminiKey)
                    if (c.customOpenaiKey !== undefined) root.customOpenaiKey = String(c.customOpenaiKey)
                    if (Array.isArray(c.customCommands)) root.customCommands = c.customCommands
                    if (Array.isArray(c.recentDictations)) root.recentDictations = c.recentDictations.slice(0, 20)
                } catch (e) {}
            }
        }
    }

    property string _cfgPayload: ""
    function saveSettings(): void {
        root._cfgPayload = JSON.stringify({
            sttProvider: root.sttProvider,
            localModel: root.localModel,
            sttLanguage: root.sttLanguage,
            micSource: root.micSource,
            outputMode: root.outputMode,
            ttsEngine: root.ttsEngine,
            ttsSpeed: root.ttsSpeed,
            ttsVoice: root.ttsVoice,
            panelPosition: root.panelPosition,
            autoHud: root.autoHud,
            autoStopSilence: root.autoStopSilence,
            memoAutoTranscribe: root.memoAutoTranscribe,
            memoExportFormat: root.memoExportFormat,
            memoPlaySpeed: root.memoPlaySpeed,
            barIndicatorEnabled: root.barIndicatorEnabled,
            barIndicatorPosition: root.barIndicatorPosition,
            customGroqKey: root.customGroqKey,
            customGeminiKey: root.customGeminiKey,
            customOpenaiKey: root.customOpenaiKey,
            customCommands: root.customCommands,
            recentDictations: (root.recentDictations || []).slice(0, 20)
        }, null, 2)
        cfgSaveProc.command = ["python3", "-c",
            "import os,pathlib,sys; p=pathlib.Path(sys.argv[1]); p.parent.mkdir(parents=True,exist_ok=True); p.write_text(os.environ.get('INIRVOICE_CFG',''),encoding='utf-8')",
            root.configPath]
        cfgSaveProc.running = false
        cfgSaveProc.running = true
    }

    Process {
        id: cfgSaveProc
        running: false
        environment: ({ INIRVOICE_CFG: root._cfgPayload })
    }

    Timer {
        id: bannerClearTimer
        interval: 4200
        repeat: false
        onTriggered: {
            root.statusBanner = ""
            root.statusIsError = false
            if (!root.busy) root.hudVisible = false
        }
    }

    function notify(msg: string, isErr: bool): void {
        root.statusBanner = msg
        root.statusIsError = Boolean(isErr)
        bannerClearTimer.restart()
    }

    function fmtDuration(sec: real): string {
        const s = Math.max(0, Math.floor(sec))
        const m = Math.floor(s / 60)
        const r = s % 60
        return `${m}:${r < 10 ? "0" : ""}${r}`
    }

    // 1. Backend Probe
    Process {
        id: probeProc
        running: false
        command: ["python3", "-B", root.backendScript, "probe"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const data = JSON.parse(String(this.text || "{}"))
                    if (data && data.ok) root.probeInfo = data
                } catch (e) {}
            }
        }
    }

    function refreshAll(): void {
        if (!KeyringStorage.loaded) KeyringStorage.fetchKeyringData()
        if (!probeProc.running) probeProc.running = true
        root.refreshMemos()
    }

    Component.onCompleted: Qt.callLater(root.refreshAll)

    // 2. Live Recorder Process (streams 20 Hz RMS bars + saves WAV)
    property string _lastAudioPath: ""
    property real _lastDuration: 0
    property var _lastWaveform: []

    Process {
        id: recordProc
        running: false
        stdinEnabled: true
        stdout: SplitParser {
            onRead: line => {
                if (!line) return
                try {
                    const msg = JSON.parse(line)
                    if (msg.type === "level") {
                        root.liveRms = Number(msg.rms || 0)
                        root.livePeak = Number(msg.peak || 0)
                        root.recordSec = Number(msg.sec || 0)
                        if (root.liveRms >= 0.045 || root.livePeak >= 0.09) root.voiceHeard = true
                        if (Array.isArray(msg.bars)) root.liveBars = msg.bars
                    } else if (msg.type === "done") {
                        root._lastAudioPath = String(msg.path || "")
                        root._lastDuration = Number(msg.duration || 0)
                        root._lastWaveform = Array.isArray(msg.waveform) ? msg.waveform : []
                        root._onRecordingFinished()
                    } else if (msg.type === "cancelled") {
                        root.phase = "idle"
                        root.liveRms = 0
                        root.hudVisible = false
                    } else if (msg.type === "error") {
                        root.phase = "idle"
                        root.liveRms = 0
                        root.notify(String(msg.error || "Recording error"), true)
                    }
                } catch (e) {}
            }
        }
    }

    function startCapture(intent: string, showHud: bool): void {
        if (root.recording) {
            root.stopCapture()
            return
        }
        if (root.busy) return
        root.captureIntent = intent
        root.phase = "recording"
        root.recordSec = 0
        root.liveRms = 0
        root.livePeak = 0
        root.voiceHeard = false
        root.statusBanner = ""
        root.statusIsError = false
        if (showHud || (!root.open && root.autoHud)) root.hudVisible = true
        const maxSec = intent === "memo" ? "600" : (intent === "command" ? "12" : "90")
        const vadSec = (root.autoStopSilence && intent !== "memo") ? "1.8" : "0"
        recordProc.command = ["python3", "-u", "-B", root.backendScript, "record", "--max-sec", maxSec, "--source", root.micSource, "--auto-stop-silence", vadSec]
        recordProc.running = true
    }

    function stopCapture(): void {
        if (!recordProc.running) return
        recordProc.write("stop\n")
    }

    function cancelCapture(): void {
        if (!recordProc.running) {
            root.stopAll()
            return
        }
        recordProc.write("cancel\n")
    }

    function _onRecordingFinished(): void {
        root.liveRms = 0
        if (root.captureIntent === "memo") {
            root.phase = "idle"
            root._saveRecordedMemo()
            return
        }
        // Dictate or Command -> Transcribe immediately!
        root._runTranscribe(root._lastAudioPath, "")
    }

    // 3. Hybrid STT Transcription (API keys passed safely via environment!)
    Process {
        id: transcribeProc
        running: false
        environment: ({
            INIRVOICE_GROQ_KEY: root.effGroqKey,
            INIRVOICE_GEMINI_KEY: root.effGeminiKey,
            INIRVOICE_OPENAI_KEY: root.effOpenaiKey
        })
        stdout: StdioCollector {
            onStreamFinished: {
                const targetMemo = root.transcribingMemoId
                root.transcribingMemoId = ""
                try {
                    const res = JSON.parse(String(this.text || "{}"))
                    if (!res.ok) {
                        root.phase = "idle"
                        root.notify(String(res.error || "Transcription failed"), true)
                        return
                    }
                    const txt = String(res.text || "").trim()
                    if (!txt) {
                        root.phase = "idle"
                        root.notify("No speech detected", true)
                        return
                    }
                    if (targetMemo.length > 0) {
                        root.phase = "idle"
                        root._updateMemoTranscript(targetMemo, txt)
                        root.notify(root.tr("memos.transcribed"), false)
                        return
                    }
                    root.lastTranscript = txt
                    if (root.captureIntent === "phrase") {
                        root.phase = "idle"
                        const cleanPhrase = txt.replace(/[.!?¡¿,]+$/g, "").trim().toLowerCase()
                        if (cleanPhrase) root.phraseDictated(cleanPhrase)
                    } else if (root.captureIntent === "command") {
                        root.phase = "executing"
                        root.runVoiceCommand(txt)
                    } else {
                        root.phase = "idle"
                        root.recentDictations = [{ text: txt, time: Qt.formatTime(new Date(), "HH:mm") }]
                            .concat(root.recentDictations.slice(0, 19))
                        root.saveSettings()
                        root.injectText(txt, root.outputMode)
                    }
                } catch (e) {
                    root.phase = "idle"
                    root.notify("Failed to parse STT response", true)
                }
            }
        }
    }

    function _runTranscribe(audioPath: string, memoId: string): void {
        root.phase = "transcribing"
        root.transcribingMemoId = memoId
        const cmd = [
            "python3", "-B", root.backendScript, "transcribe",
            "--audio", audioPath,
            "--provider", root.sttProvider,
            "--language", root.sttLanguage
        ]
        if (root.effectiveLocalModel) {
            cmd.push("--model", root.effectiveLocalModel)
        }
        transcribeProc.command = cmd
        transcribeProc.running = true
    }

    // 4. Wayland Text Injection (wtype / ydotool / wl-copy)
    property string _injectPayload: ""
    Process {
        id: injectProc
        running: false
        environment: ({ INIRVOICE_TEXT: root._injectPayload })
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const res = JSON.parse(String(this.text || "{}"))
                    if (res.typed) root.notify(root.tr("dictate.typed") + ` (${res.method})`, false)
                    else if (res.copied) root.notify(root.tr("dictate.copied"), false)
                } catch (e) {}
            }
        }
    }

    function injectText(text: string, mode: string): void {
        if (!text || !text.trim()) return
        if (mode === "type" || mode === "both") root.hudVisible = false
        root._injectPayload = text
        injectProc.command = ["python3", "-B", root.backendScript, "inject", "--mode", mode || "type"]
        injectProc.running = false
        injectProc.running = true
    }

    // 5. Voice Memos Library & Playback
    Process {
        id: memoListProc
        running: false
        command: ["python3", "-B", root.backendScript, "memos", "list"]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const res = JSON.parse(String(this.text || "{}"))
                    if (res.ok && Array.isArray(res.memos)) root.memos = res.memos
                    if (res.ok && res.stats) root.memosStats = res.stats
                } catch (e) {}
            }
        }
    }

    property string _memoTranscriptPayload: ""
    property bool _autoTranscribeAfterSave: false
    Process {
        id: memoOpProc
        running: false
        environment: ({ INIRVOICE_TEXT: root._memoTranscriptPayload })
        stdout: StdioCollector {
            onStreamFinished: {
                const wantAuto = root._autoTranscribeAfterSave
                root._autoTranscribeAfterSave = false
                try {
                    const res = JSON.parse(String(this.text || "{}"))
                    if (res.ok && Array.isArray(res.memos)) root.memos = res.memos
                    if (res.ok && res.stats) root.memosStats = res.stats
                    if (res.exported) root.notify(root.tr("memos.exported"), false)
                    if (wantAuto && res.ok && res.memo && root.sttReady) {
                        root.transcribeMemo(String(res.memo.id), String(res.memo.path))
                    }
                } catch (e) {}
            }
        }
    }

    function refreshMemos(): void {
        if (!memoListProc.running) memoListProc.running = true
    }

    function _saveRecordedMemo(): void {
        root._autoTranscribeAfterSave = root.memoAutoTranscribe && root.sttReady
        memoOpProc.command = [
            "python3", "-B", root.backendScript, "memos", "save",
            "--audio", root._lastAudioPath,
            "--duration", String(root._lastDuration),
            "--waveform", JSON.stringify(root._lastWaveform)
        ]
        memoOpProc.running = false
        memoOpProc.running = true
        root.notify(root.tr("memos.saved"), false)
    }

    function togglePinMemo(memoId: string): void {
        memoOpProc.command = ["python3", "-B", root.backendScript, "memos", "toggle-pin", "--id", memoId]
        memoOpProc.running = false
        memoOpProc.running = true
    }

    function cycleMemoTag(memoId: string, currentTag: string): void {
        const tags = ["note", "idea", "meeting", "todo"]
        const idx = tags.indexOf(currentTag || "note")
        const next = tags[(idx + 1) % tags.length]
        memoOpProc.command = ["python3", "-B", root.backendScript, "memos", "set-tag", "--id", memoId, "--tag", next]
        memoOpProc.running = false
        memoOpProc.running = true
    }

    function openMemoExportFolder(): void {
        memoOpProc.command = ["python3", "-B", root.backendScript, "memos", "open-exports"]
        memoOpProc.running = false
        memoOpProc.running = true
    }

    function transcribeMemo(memoId: string, audioPath: string): void {
        if (root.busy) return
        root._runTranscribe(audioPath, memoId)
    }

    function _updateMemoTranscript(memoId: string, txt: string): void {
        root._memoTranscriptPayload = txt
        memoOpProc.command = ["python3", "-B", root.backendScript, "memos", "update-transcript", "--id", memoId]
        memoOpProc.running = false
        memoOpProc.running = true
    }

    function clearDictations(): void {
        root.recentDictations = []
        root.saveSettings()
    }

    function renameMemo(memoId: string, newTitle: string): void {
        const t = (newTitle || "").trim()
        if (!memoId || !t) return
        root._memoTranscriptPayload = t
        memoOpProc.command = ["python3", "-B", root.backendScript, "memos", "rename", "--id", memoId]
        memoOpProc.running = false
        memoOpProc.running = true
    }

    Process {
        id: hotkeysProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                const msg = String(this.text || "").trim()
                if (msg) root.notify(msg, false)
            }
        }
    }

    function installNiriHotkeys(): void {
        hotkeysProc.command = ["bash", root.choicesScript, "install"]
        hotkeysProc.running = false
        hotkeysProc.running = true
    }

    function exportMemo(memoId: string): void {
        memoOpProc.command = ["python3", "-B", root.backendScript, "memos", "export", "--id", memoId, "--format", root.memoExportFormat]
        memoOpProc.running = false
        memoOpProc.running = true
    }

    function deleteMemo(memoId: string): void {
        if (root.playingMemoId === memoId) root.stopPlayback()
        memoOpProc.command = ["python3", "-B", root.backendScript, "memos", "delete", "--id", memoId]
        memoOpProc.running = false
        memoOpProc.running = true
    }

    Timer {
        id: playTickTimer
        interval: 80
        repeat: true
        running: playProc.running && root.playingMemoId.length > 0
        onTriggered: {
            root.playPosSec = Math.min(root.playDurationSec, root.playPosSec + 0.08 * root.memoPlaySpeed)
        }
    }

    Process {
        id: playProc
        running: false
        onExited: {
            root.playingMemoId = ""
            root.playingMemoPath = ""
            root.playPosSec = 0
        }
    }

    function playMemoAt(memoId: string, audioPath: string, durationSec: real, startSec: real): void {
        root.stopPlayback()
        const dur = Math.max(0.1, Number(durationSec || 0))
        const pos = Math.max(0, Math.min(dur - 0.1, Number(startSec || 0)))
        const players = root.probeInfo.players || []
        let cmd = ["ffplay", "-nodisp", "-autoexit", "-loglevel", "quiet"]
        if (pos > 0.05) cmd = cmd.concat(["-ss", pos.toFixed(2)])
        if (Math.abs(root.memoPlaySpeed - 1.0) > 0.05) cmd = cmd.concat(["-af", `atempo=${root.memoPlaySpeed.toFixed(2)}`])
        cmd.push(audioPath)
        if (!players.includes("ffplay")) {
            if (players.includes("pw-play")) cmd = ["pw-play", audioPath]
            else if (players.includes("paplay")) cmd = ["paplay", audioPath]
            else if (players.includes("aplay")) cmd = ["aplay", "-q", audioPath]
        }
        root.playingMemoId = memoId
        root.playingMemoPath = audioPath
        root.playDurationSec = dur
        root.playPosSec = pos
        playProc.command = cmd
        playProc.running = true
    }

    function togglePlayMemo(memoId: string, audioPath: string, durationSec: real): void {
        if (root.playingMemoId === memoId && playProc.running) {
            root.stopPlayback()
            return
        }
        root.playMemoAt(memoId, audioPath, durationSec, 0)
    }

    function stopPlayback(): void {
        if (playProc.running) playProc.running = false
        root.playingMemoId = ""
        root.playingMemoPath = ""
        root.playPosSec = 0
    }

    // 6. Bilingual Voice Commands & Routines
    property string _cmdPayload: ""
    property string _draftActionsPayload: ""
    Process {
        id: cmdProc
        running: false
        environment: ({
            INIRVOICE_TEXT: root._cmdPayload,
            INIRVOICE_DRAFT_ACTIONS: root._draftActionsPayload
        })
        stdout: StdioCollector {
            onStreamFinished: {
                root.phase = "idle"
                try {
                    const res = JSON.parse(String(this.text || "{}"))
                    if (res.matched) {
                        root.lastCommandLabel = String(res.label || "")
                        root.lastCommandSpoken = String(res.spoken || "")
                        root.notify(`✓ ${res.label}`, false)
                    } else {
                        root.notify(root.tr("commands.noMatch", { text: String(res.spoken || "") }), true)
                    }
                } catch (e) {}
            }
        }
    }

    Process {
        id: stopBgProc
        running: false
        command: ["python3", "-B", root.backendScript, "stop-bg-media"]
        onExited: {
            root.bgMediaActive = false
            root.notify(root.tr("routines.bgStopped"), false)
        }
    }

    function stopBgMedia(): void {
        stopBgProc.running = false
        stopBgProc.running = true
    }

    function runVoiceCommand(phrase: string): void {
        if (!phrase || !phrase.trim()) return
        root._cmdPayload = phrase
        root._draftActionsPayload = ""
        cmdProc.command = ["python3", "-B", root.backendScript, "command"]
        cmdProc.running = false
        cmdProc.running = true
    }

    function runRoutineById(routineId: string): void {
        if (!routineId) return
        const found = (root.customCommands || []).find((it, i) => String(it?.id || `rtn-legacy-${i}`) === routineId)
        if (found) {
            const norm = root.normalizeRoutine(found, 0)
            if (norm.actions.some(a => a.type === "media_audio" || a.type === "media_video")) root.bgMediaActive = true
        }
        root._cmdPayload = ""
        root._draftActionsPayload = ""
        cmdProc.command = ["python3", "-B", root.backendScript, "command", "--routine-id", routineId]
        cmdProc.running = false
        cmdProc.running = true
    }

    function testRoutineDraft(actions: var): void {
        if (!Array.isArray(actions) || actions.length === 0) return
        if (actions.some(a => a.type === "media_audio" || a.type === "media_video")) root.bgMediaActive = true
        root._cmdPayload = ""
        root._draftActionsPayload = JSON.stringify(actions)
        cmdProc.command = ["python3", "-B", root.backendScript, "command", "--test-draft"]
        cmdProc.running = false
        cmdProc.running = true
    }

    function saveRoutine(routineObj: var): void {
        if (!routineObj) return
        const phrase = String(routineObj.phrase || "").trim()
        const actions = Array.isArray(routineObj.actions) ? routineObj.actions : []
        if (!phrase || actions.length === 0) return
        const id = String(routineObj.id || "").trim() || `rtn-${Date.now()}-${Math.floor(Math.random() * 9999)}`
        const clean = {
            id: id,
            name: String(routineObj.name || phrase).trim(),
            phrase: phrase,
            aliases: String(routineObj.aliases || "").trim(),
            icon: String(routineObj.icon || "bolt"),
            enabled: routineObj.enabled !== false,
            actions: actions
        }
        const list = (root.customCommands || []).slice()
        const idx = list.findIndex((it, i) => String(it?.id || `rtn-legacy-${i}`) === id)
        if (idx >= 0) list[idx] = clean
        else list.unshift(clean)
        root.customCommands = list
        root.saveSettings()
        root.notify(root.tr("commands.routineSaved"), false)
    }

    function toggleRoutineEnabled(idx: int): void {
        const list = (root.customCommands || []).slice()
        if (idx < 0 || idx >= list.length) return
        const cur = root.normalizeRoutine(list[idx], idx)
        cur.enabled = !cur.enabled
        list[idx] = cur
        root.customCommands = list
        root.saveSettings()
    }

    function addCustomCommand(phrase: string, shellCmd: string): void {
        const p = phrase.trim()
        const c = shellCmd.trim()
        if (!p || !c) return
        root.saveRoutine({ id: "", name: p, phrase: p, aliases: "", icon: "terminal", enabled: true, actions: [{ type: "shell", command: c }] })
    }

    function removeCustomCommand(idx: int): void {
        const next = root.customCommands.filter((_, i) => i !== idx)
        root.customCommands = next
        root.saveSettings()
    }

    // 7. Text-to-Speech (Piper / Edge-TTS / espeak-ng)
    property string _speakPayload: ""
    Process {
        id: speakProc
        running: false
        environment: ({ INIRVOICE_TEXT: root._speakPayload })
        stdout: SplitParser {
            onRead: line => {
                if (!line) return
                try {
                    const msg = JSON.parse(line)
                    if (msg.type === "speaking") {
                        root.phase = "speaking"
                        if (msg.text && !root.speakDraft.trim()) root.speakDraft = String(msg.text)
                    } else if (msg.type === "done") {
                        root.phase = "idle"
                    } else if (msg.type === "error") {
                        root.phase = "idle"
                        root.notify(String(msg.error || "TTS error"), true)
                    }
                } catch (e) {}
            }
        }
        onExited: if (root.phase === "speaking") root.phase = "idle"
    }

    function speakText(text: string): void {
        if (!text || !text.trim()) {
            root.notify(root.tr("speak.emptyWarn"), true)
            return
        }
        root.stopSpeaking()
        root.phase = "speaking"
        root._speakPayload = text
        speakProc.command = [
            "python3", "-u", "-B", root.backendScript, "speak",
            "--source", "stdin",
            "--engine", root.ttsEngine,
            "--speed", String(root.ttsSpeed),
            "--voice", root.ttsVoice,
            "--language", root.commandLangCode
        ]
        speakProc.running = true
    }

    function speakFromSource(source: string): void {
        root.stopSpeaking()
        root.phase = "speaking"
        if (!root.open && root.autoHud) root.hudVisible = true
        speakProc.command = [
            "python3", "-u", "-B", root.backendScript, "speak",
            "--source", source,
            "--engine", root.ttsEngine,
            "--speed", String(root.ttsSpeed),
            "--voice", root.ttsVoice,
            "--language", root.commandLangCode
        ]
        speakProc.running = true
    }

    function stopSpeaking(): void {
        if (speakProc.running) speakProc.running = false
        if (root.phase === "speaking") root.phase = "idle"
    }

    // 8. Offline Whisper Model Downloader & 1-click Local Runtime Setup
    Process {
        id: runtimeSetupProc
        running: false
        stdout: SplitParser {
            onRead: line => {
                if (!line) return
                try {
                    const msg = JSON.parse(line)
                    if (msg.type === "status") {
                        root.statusBanner = String(msg.message || "")
                    } else if (msg.type === "done") {
                        root.refreshAll()
                        root.notify("Whisper + TTS runtime installed", false)
                    } else if (msg.type === "error") {
                        root.notify(String(msg.error || "Runtime setup failed"), true)
                    }
                } catch (e) {}
            }
        }
    }

    function installLocalRuntime(): void {
        if (root.isDownloading) return
        root.statusBanner = "Installing Whisper + TTS..."
        runtimeSetupProc.command = ["python3", "-u", "-B", root.backendScript, "setup-runtime"]
        runtimeSetupProc.running = false
        runtimeSetupProc.running = true
    }

    Process {
        id: downloadProc
        running: false
        stdout: SplitParser {
            onRead: line => {
                if (!line) return
                try {
                    const msg = JSON.parse(line)
                    if (msg.type === "progress") {
                        root.downloadPct = Number(msg.pct || 0)
                        root.downloadMb = Number(msg.mb || 0)
                        root.downloadTotalMb = Number(msg.totalMb || 0)
                        root.downloadSpeedKbs = Number(msg.speedKbs || 0)
                        root.downloadStage = String(msg.stage || "downloading")
                    } else if (msg.type === "done") {
                        const doneId = String(msg.id || root.downloadingModelId)
                        root.downloadingModelId = ""
                        root.downloadPct = 0
                        root.downloadMb = 0
                        root.downloadTotalMb = 0
                        root.downloadSpeedKbs = 0
                        root.downloadStage = ""
                        if (doneId) {
                            root.localModel = doneId
                            root.saveSettings()
                        }
                        root.refreshAll()
                        root.notify(`Whisper ${doneId} ready`, false)
                    } else if (msg.type === "cancelled") {
                        root.downloadingModelId = ""
                        root.downloadPct = 0
                        root.downloadMb = 0
                        root.downloadTotalMb = 0
                        root.downloadSpeedKbs = 0
                        root.downloadStage = ""
                    } else if (msg.type === "error") {
                        root.downloadingModelId = ""
                        root.downloadStage = ""
                        root.notify(String(msg.error || "Download failed"), true)
                    }
                } catch (e) {}
            }
        }
        onExited: {
            if (root.downloadingModelId.length > 0) {
                root.downloadingModelId = ""
                root.downloadStage = ""
            }
        }
    }

    Process {
        id: deleteModelProc
        running: false
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const res = JSON.parse(String(this.text || "{}"))
                    if (res.ok) {
                        if (root.localModel === String(res.id || "")) {
                            root.localModel = ""
                            root.saveSettings()
                        }
                        root.refreshAll()
                        root.notify(root.tr("settings.modelDeleted"), false)
                    }
                } catch (e) {}
            }
        }
    }

    function downloadModel(modelId: string): void {
        if (root.isDownloading) return
        root.downloadingModelId = modelId
        root.downloadPct = 0
        root.downloadMb = 0
        root.downloadTotalMb = 0
        root.downloadSpeedKbs = 0
        root.downloadStage = "connecting"
        downloadProc.command = ["python3", "-u", "-B", root.backendScript, "download-model", "--name", modelId]
        downloadProc.running = false
        downloadProc.running = true
    }

    function cancelDownload(): void {
        if (downloadProc.running) downloadProc.running = false
        root.downloadingModelId = ""
        root.downloadPct = 0
        root.downloadMb = 0
        root.downloadTotalMb = 0
        root.downloadSpeedKbs = 0
        root.downloadStage = ""
        root.notify(root.tr("settings.downloadCancelled"), false)
    }

    function selectLocalModel(modelId: string): void {
        if (!modelId) return
        root.localModel = modelId
        root.saveSettings()
        root.notify(`Whisper → ${modelId}`, false)
    }

    function deleteModel(modelId: string): void {
        if (!modelId || root.isDownloading) return
        deleteModelProc.command = ["python3", "-B", root.backendScript, "delete-model", "--name", modelId]
        deleteModelProc.running = false
        deleteModelProc.running = true
    }

    function stopAll(): void {
        if (recordProc.running) recordProc.write("cancel\n")
        if (transcribeProc.running) transcribeProc.running = false
        root.stopSpeaking()
        root.stopPlayback()
        if (root.bgMediaActive) root.stopBgMedia()
        root.phase = "idle"
        root.liveRms = 0
        root.hudVisible = false
    }
}

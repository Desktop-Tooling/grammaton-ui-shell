module actor_shell.shell_app;

import app_essentials;
import beam;
import dew;
import dui;
import dui.updates_diagnostics;
import std.conv : to;
import std.format : format;
import std.process : browse;
import std.string : strip;

version (Windows)
    import actor_shell.win32_host : requestWin32Quit;

enum string actorShellVersion = import("VERSION").strip;

private __gshared size_t g_demoMessages;
private __gshared ActorId g_responderId;

private void demoResponder(Actor* self) nothrow
{
    Message msg;
    foreach (_; 0 .. 10_000)
    {
        if (self.receive(msg))
        {
            g_demoMessages++;
            return;
        }
        gScheduler.tick();
    }
}

private void demoSender(Actor* self) nothrow
{
    send(g_responderId, self.id, null, 0);
}

struct ActorShellState
{
    DuiApp ui;
    State!size_t activePage;
    State!float scrollY;
    State!bool autoCheckUpdates;
    State!bool verboseLogs;
    State!string statusLine;
    State!string diagFeedback;
    State!size_t refreshTick;

    size_t cyclesCompleted;
    size_t messagesDelivered;
    AppEssentials essentials;

    void setup() @trusted
    {
        activePage = State!size_t(0);
        scrollY = State!float(0);
        autoCheckUpdates = State!bool(true);
        verboseLogs = State!bool(false);
        statusLine = State!string("Actor runtime idle — click Run Actor Cycle to dispatch fibers.");
        diagFeedback = State!string("");
        refreshTick = State!size_t(0);

        ui.bind(activePage);
        ui.bind(scrollY);
        ui.bind(autoCheckUpdates);
        ui.bind(verboseLogs);
        ui.bind(statusLine);
        ui.bind(diagFeedback);
        ui.bind(refreshTick);

        ensureEssentials();
    }

    AppEssentials ensureEssentials() @trusted
    {
        if (essentials !is null)
            return essentials;

        BuildInfo info;
        info.appId = "grammaton-ui-shell";
        info.appName = "Grammaton UI Shell";
        info.appVersion = actorShellVersion;
        info.buildId = actorShellVersion;
        info.toolkit = "D + dui/dew (SoftwareBackend) + libbeam_d";
        info.repoSlug = "Desktop-Tooling/grammaton-ui-shell";
        info.issuesUrl = "https://github.com/Desktop-Tooling/grammaton-ui-shell/issues";

        essentials = new AppEssentials(info, false);
        auto selfPtr = &this;
        essentials.daemonStatusProvider = () @trusted {
            return format("libbeam_d actors=%d cycles=%d msgs=%d",
                actorCount, selfPtr.cyclesCompleted, selfPtr.messagesDelivered);
        };
        essentials.onRequestQuit = () @trusted {
            version (Windows)
                requestWin32Quit();
        };

        auto snap = essentials.snapshot();
        autoCheckUpdates = snap.autoCheckEnabled;
        verboseLogs = snap.verboseLogging;
        return essentials;
    }

    void runActorCycle() @trusted
    {
        ensureScheduler();
        gScheduler.init();
        actorCount = 0;
        foreach (i; 0 .. maxActors)
            actorTable[i] = null;

        g_demoMessages = 0;
        auto responder = spawn(&demoResponder);
        if (responder !is null)
        {
            g_responderId = responder.id;
            spawn(&demoSender);
            run();
            cyclesCompleted++;
            messagesDelivered += g_demoMessages;
            statusLine = format("Completed actor ping/pong cycle #%d (delivered %d message(s)).",
                cyclesCompleted, messagesDelivered);
        }
        else
        {
            statusLine = "Failed to allocate actor fiber.";
        }
        if (essentials !is null)
            essentials.logger.info(statusLine.value);
        refreshTick = refreshTick.value + 1;
    }

    Widget buildRoot(ref UiBuilder b) @trusted
    {
        const bool isDark = ui.theme.mode == ThemeMode.dark;
        auto themeBtn = StyledButton(
            isDark ? "Light Theme" : "Dark Theme",
            ButtonVariant.bordered,
            () @trusted {
                ui.theme.setMode(isDark ? ThemeMode.light : ThemeMode.dark);
                refreshTick = refreshTick.value + 1;
            }
        );

        auto topBar = Toolbar(
            HStack(
                Label("Grammaton UI Shell", LabelStyle.title3),
                Badge("v" ~ actorShellVersion, BadgeVariant.accent)
            ).spacing(8).alignItems(AlignItems.Center),
            Spacer(),
            themeBtn
        );

        auto sidebar = Sidebar(
            ["Workspace", "Updates & Diagnostics"],
            activePage
        );

        Widget content = PageStack(
            activePage.value,
            buildWorkspacePage(),
            buildUpdatesDiagnosticsPage()
        );

        auto bodySplit = SplitView(
            sidebar,
            Container(content).padding(16).width(Length.percent(100)).height(Length.percent(100))
        );

        auto footer = StatusBar(
            Label(statusLine.value, LabelStyle.secondary),
            Label(format("Cycles: %d | Delivered: %d | Theme: %s",
                cyclesCompleted, messagesDelivered, isDark ? "Dark" : "Light"), LabelStyle.tertiary)
        );

        return hintSurface(
            VStack(topBar, Separator(false), bodySplit, Separator(false), footer)
                .width(Length.percent(100))
                .height(Length.percent(100))
                .alignItems(AlignItems.Stretch),
            SurfaceRole.window
        );
    }

    private Widget buildWorkspacePage() @trusted
    {
        auto runtimeCard = Card(
            CardHeader("Actor Supervision & Mailbox Runtime (libbeam_d)",
                "Cooperative M:N fiber scheduler with lock-free MPSC actor mailboxes and reduction preemption."),
            HStack(
                Badge(format("Cycles: %d", cyclesCompleted), BadgeVariant.accent),
                Badge(format("Messages: %d", messagesDelivered), BadgeVariant.secondary),
                Badge(format("Runnable fibers: %d", gScheduler.runnableCount()), BadgeVariant.outline),
                Spacer()
            ).spacing(8),
            HStack(
                StyledButton("Run Actor Cycle", ButtonVariant.accent, () @trusted { runActorCycle(); }),
                StyledButton("Updates & Diagnostics", ButtonVariant.bordered, () @trusted { activePage = 1; }),
                Spacer()
            ).spacing(8)
        );

        auto phaseCard = Card(
            CardHeader("Grammaton Architecture Subsystems",
                "Workspace crates: libbeam_d (actor runtime), libglaze_2d (2D backend), libshell_bridge (OS IPC), actor_shell (DUI host)."),
            Label("Renderer backend: dew SoftwareBackend / Win32 StretchDIBits host with live light & dark theme transitions.",
                LabelStyle.body),
            Label("Built-in diagnostics: rotating log buffer, redacted support summary, and verified GitHub Release self-update.",
                LabelStyle.secondary)
        );

        return VStack(
            Label("ActorShell Workspace", LabelStyle.title2),
            runtimeCard,
            phaseCard
        ).spacing(12).width(Length.percent(100)).alignItems(AlignItems.Stretch);
    }

    private Widget buildUpdatesDiagnosticsPage() @trusted
    {
        ensureEssentials();
        auto snap = essentials.snapshot();
        if (snap.autoCheckEnabled != autoCheckUpdates.value)
            essentials.setAutoCheck(autoCheckUpdates.value);
        if (snap.verboseLogging != verboseLogs.value)
            essentials.setVerboseLogging(verboseLogs.value);

        UpdatesDiagnosticsModel m;
        m.appName = snap.appName;
        m.currentVersion = snap.currentVersion;
        m.buildId = snap.buildId;
        m.installChannel = snap.installChannel;
        m.updatePolicy = snap.updatePolicy;
        m.updateStatus = snap.updateStatus;
        m.statusMessage = snap.statusMessage;
        m.latestVersion = snap.latestVersion;
        m.managedCommand = snap.managedCommand;
        m.releaseNotesUrl = snap.releaseNotesUrl;
        m.canApply = snap.canApply;
        m.busy = snap.busy;
        m.osVersion = snap.osVersion;
        m.toolkit = snap.toolkit;
        m.daemonStatus = snap.daemonStatus;
        m.configDir = snap.configDir;
        m.dataDir = snap.dataDir;
        m.executablePath = snap.executablePath;
        m.logFilePath = snap.logFilePath;
        m.logsDir = snap.logsDir;
        m.feedbackMessage = diagFeedback.value;

        auto selfPtr = &this;
        UpdatesDiagnosticsActions acts;
        acts.onCheckForUpdates = () @trusted {
            selfPtr.essentials.checkForUpdates();
            selfPtr.refreshTick = selfPtr.refreshTick.value + 1;
        };
        acts.onInstallUpdate = () @trusted {
            selfPtr.essentials.installUpdate();
            selfPtr.refreshTick = selfPtr.refreshTick.value + 1;
        };
        acts.onOpenReleaseNotes = () @trusted {
            auto s2 = selfPtr.essentials.snapshot();
            if (s2.releaseNotesUrl.length)
                browse(s2.releaseNotesUrl);
        };
        acts.onCopyDebugInfo = () @trusted {
            const ok = selfPtr.essentials.copyDebugInfo();
            selfPtr.diagFeedback = ok
                ? "Copied redacted debug information to clipboard."
                : "Clipboard copy unavailable on this host.";
        };
        acts.onExportDebugDump = () @trusted {
            auto p = selfPtr.essentials.exportDebugDumpFile();
            selfPtr.diagFeedback = "Exported debug dump to " ~ p;
        };
        acts.onOpenLogFile = () @trusted {
            selfPtr.essentials.openLogFile();
        };
        acts.onOpenLogsFolder = () @trusted {
            selfPtr.essentials.openLogsFolder();
        };
        acts.onSendFeedback = () @trusted {
            browse("https://github.com/Desktop-Tooling/grammaton-ui-shell/issues");
        };

        auto section = UpdatesDiagnosticsSection(m, acts, autoCheckUpdates, verboseLogs);
        return ScrollPanel(scrollY, 540, section)
            .width(Length.percent(100))
            .height(Length.percent(100));
    }
}

int runHeadlessSmokeTest() @trusted
{
    import std.stdio : writeln;

    ActorShellState state;
    state.setup();
    state.runActorCycle();
    assert(state.cyclesCompleted == 1);
    assert(state.messagesDelivered == 1);

    auto backend = new SoftwareBackend(1080, 720);
    auto selfPtr = &state;
    state.ui.init((ref UiBuilder b) {
        return selfPtr.buildRoot(b);
    }, backend);
    state.ui.dew.resize(1080, 720);
    state.ui.frame();
    assert(state.ui.dew.list.cmds.length > 0);

    // Switch to Updates & Diagnostics page and verify rendering + dark mode
    state.activePage = 1;
    state.ui.frame();
    assert(state.ui.dew.list.cmds.length > 0);

    state.ui.theme.setMode(ThemeMode.dark);
    state.ui.frame(250f);
    assert(state.ui.dew.list.cmds.length > 0);

    writeln("actor-shell headless smoke test PASSED (v", actorShellVersion,
        ", actor cycles=", state.cyclesCompleted, ", light/dark Updates & Diagnostics rendered).");
    return 0;
}

unittest
{
    assert(actorShellVersion.length > 0);
    ActorShellState state;
    state.setup();
    state.runActorCycle();
    assert(state.cyclesCompleted == 1);
    assert(state.messagesDelivered == 1);

    auto snap = state.essentials.snapshot();
    assert(snap.appId == "grammaton-ui-shell");
    assert(snap.currentVersion == actorShellVersion);

    auto backend = new SoftwareBackend(960, 680);
    auto selfPtr = &state;
    state.ui.init((ref UiBuilder b) {
        return selfPtr.buildRoot(b);
    }, backend);
    state.ui.dew.resize(960, 680);
    state.ui.frame();
    assert(state.ui.dew.list.cmds.length > 0);

    state.activePage = 1;
    state.ui.frame();
    assert(state.ui.dew.list.cmds.length > 0);
}

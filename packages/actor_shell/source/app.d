module app;

import actor_shell.shell_app;
import std.algorithm : canFind;

version (Windows)
    import actor_shell.win32_host : runWin32DesktopWindow;

int main(string[] args)
{
    if (args.canFind("--headless-test"))
        return runHeadlessSmokeTest();

    version (Windows)
    {
        ActorShellState state;
        state.setup();
        state.runActorCycle();
        auto selfPtr = &state;
        state.ui.init((ref b) {
            return selfPtr.buildRoot(b);
        }, null);

        runWin32DesktopWindow(
            state.ui,
            "Grammaton UI Shell — v" ~ actorShellVersion,
            1080,
            720,
            (float deltaY) @safe {
                if (state.activePage.value == 1)
                {
                    float next = state.scrollY.value + deltaY;
                    if (next < 0) next = 0;
                    state.scrollY = next;
                }
            }
        );
        return 0;
    }
    else
    {
        return runHeadlessSmokeTest();
    }
}

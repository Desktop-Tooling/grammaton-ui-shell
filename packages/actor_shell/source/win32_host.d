module actor_shell.win32_host;

version (Windows)
{
    import core.sys.windows.windows;
    import std.stdio : stderr;
    import std.utf : toUTF16z;
    import dew;
    import dui;

    private struct HostContext
    {
        DuiApp* app;
        SoftwareBackend backend;
        void delegate(float) @safe onWheel;
        HWND hwnd;
        uint[] bgraBuf;
        bool lastDarkTitlebar;
    }

    private __gshared HostContext* g_ctx;

    private alias DwmSetWindowAttributeFn = extern (Windows) HRESULT function(
        HWND hwnd,
        DWORD dwAttribute,
        const(void)* pvAttribute,
        DWORD cbAttribute
    ) nothrow @nogc;

    private __gshared DwmSetWindowAttributeFn g_dwmSetAttr;
    private __gshared bool g_dwmLoaded;

    private void syncTitlebarTheme(HostContext* ctx) nothrow @trusted
    {
        if (ctx is null || ctx.hwnd is null || ctx.app is null)
            return;
        if (!g_dwmLoaded)
        {
            g_dwmLoaded = true;
            auto hMod = LoadLibraryW("dwmapi.dll"w.ptr);
            if (hMod !is null)
                g_dwmSetAttr = cast(DwmSetWindowAttributeFn) GetProcAddress(hMod, "DwmSetWindowAttribute");
        }
        if (g_dwmSetAttr is null)
            return;
        const bool isDark = ctx.app.theme.mode == ThemeMode.dark;
        if (isDark == ctx.lastDarkTitlebar)
            return;
        ctx.lastDarkTitlebar = isDark;
        BOOL val = isDark ? TRUE : FALSE;
        enum DWORD DWMWA_USE_IMMERSIVE_DARK_MODE = 20;
        g_dwmSetAttr(ctx.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &val, BOOL.sizeof);
    }

    private void swizzleAndBlit(HostContext* ctx, HDC hdc) nothrow @trusted
    {
        if (ctx is null || ctx.backend is null || ctx.hwnd is null)
            return;
        const uint srcW = ctx.backend.width;
        const uint srcH = ctx.backend.height;
        const pxCount = cast(size_t) srcW * cast(size_t) srcH;
        if (srcW == 0 || srcH == 0 || ctx.backend.pixels.length < pxCount * 4)
            return;

        if (ctx.bgraBuf.length < pxCount)
            ctx.bgraBuf.length = pxCount;

        auto src = ctx.backend.pixels.ptr;
        auto dst = ctx.bgraBuf.ptr;
        foreach (i; 0 .. pxCount)
        {
            const base = i * 4;
            const uint r = src[base + 0];
            const uint g = src[base + 1];
            const uint b = src[base + 2];
            const uint a = src[base + 3];
            dst[i] = (a << 24) | (r << 16) | (g << 8) | b;
        }

        BITMAPINFO bmi;
        bmi.bmiHeader.biSize = BITMAPINFOHEADER.sizeof;
        bmi.bmiHeader.biWidth = cast(int) srcW;
        bmi.bmiHeader.biHeight = -cast(int) srcH;
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;

        RECT rc;
        GetClientRect(ctx.hwnd, &rc);
        const int dstW = rc.right - rc.left;
        const int dstH = rc.bottom - rc.top;

        StretchDIBits(
            hdc,
            0, 0, dstW, dstH,
            0, 0, cast(int) srcW, cast(int) srcH,
            cast(void*) ctx.bgraBuf.ptr,
            &bmi,
            DIB_RGB_COLORS,
            SRCCOPY
        );
    }

    private void renderAndPresent(HostContext* ctx) @trusted
    {
        if (ctx is null || ctx.app is null || ctx.hwnd is null)
            return;
        syncTitlebarTheme(ctx);
        ctx.app.frame(16f);
        HDC hdc = GetDC(ctx.hwnd);
        if (hdc !is null)
        {
            scope (exit) ReleaseDC(ctx.hwnd, hdc);
            swizzleAndBlit(ctx, hdc);
        }
    }

    private void syncClientSize(HostContext* ctx) @trusted
    {
        if (ctx is null || ctx.hwnd is null || ctx.app is null)
            return;
        RECT rc;
        if (!GetClientRect(ctx.hwnd, &rc))
            return;
        int w = rc.right - rc.left;
        int h = rc.bottom - rc.top;
        if (w <= 0 || h <= 0)
            return;
        ctx.app.dew.syncFromFramebuffer(w, h, ScaleFactor(1.0f, 1.0f));
        ctx.app.resize(cast(float) w, cast(float) h);
    }

    private PointerEvent makePointerEvent(LPARAM lp, PointerPhase phase, bool pressed) pure @nogc nothrow
    {
        int x = cast(short)(lp & 0xFFFF);
        int y = cast(short)((lp >> 16) & 0xFFFF);
        PointerEvent ev;
        ev.x = cast(float) x;
        ev.y = cast(float) y;
        ev.kind = PointerKind.Mouse;
        ev.phase = phase;
        ev.button = PointerButton.Left;
        ev.pressed = pressed;
        ev.primary = true;
        return ev;
    }

    private const(char)[] mapVirtualKey(WPARAM vk) pure @nogc nothrow
    {
        switch (vk)
        {
            case VK_BACK:   return "Backspace";
            case VK_TAB:    return "Tab";
            case VK_RETURN: return "Enter";
            case VK_ESCAPE: return "Escape";
            case VK_DELETE: return "Delete";
            case VK_LEFT:   return "ArrowLeft";
            case VK_RIGHT:  return "ArrowRight";
            case VK_UP:     return "ArrowUp";
            case VK_DOWN:   return "ArrowDown";
            case VK_HOME:   return "Home";
            case VK_END:    return "End";
            default:        return null;
        }
    }

    private extern (Windows) LRESULT wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) nothrow
    {
        auto ctx = g_ctx;
        try
        {
            switch (msg)
            {
                case WM_SIZE:
                    if (ctx !is null)
                    {
                        syncClientSize(ctx);
                        renderAndPresent(ctx);
                    }
                    return 0;

                case WM_ERASEBKGND:
                    return 1;

                case WM_PAINT:
                {
                    PAINTSTRUCT ps;
                    HDC hdc = BeginPaint(hwnd, &ps);
                    if (ctx !is null)
                    {
                        syncTitlebarTheme(ctx);
                        ctx.app.frame(0);
                        swizzleAndBlit(ctx, hdc);
                    }
                    EndPaint(hwnd, &ps);
                    return 0;
                }

                case WM_MOUSEMOVE:
                    if (ctx !is null)
                    {
                        bool down = (wp & MK_LBUTTON) != 0;
                        ctx.app.pointer(makePointerEvent(lp, PointerPhase.Move, down));
                        renderAndPresent(ctx);
                    }
                    return 0;

                case WM_LBUTTONDOWN:
                    SetCapture(hwnd);
                    if (ctx !is null)
                    {
                        ctx.app.pointer(makePointerEvent(lp, PointerPhase.Down, true));
                        renderAndPresent(ctx);
                    }
                    return 0;

                case WM_LBUTTONUP:
                    ReleaseCapture();
                    if (ctx !is null)
                    {
                        ctx.app.pointer(makePointerEvent(lp, PointerPhase.Up, false));
                        renderAndPresent(ctx);
                    }
                    return 0;

                case WM_MOUSEWHEEL:
                    if (ctx !is null && ctx.onWheel !is null)
                    {
                        short delta = cast(short)((wp >> 16) & 0xFFFF);
                        ctx.onWheel(cast(float)(-delta) * 0.4f);
                        renderAndPresent(ctx);
                    }
                    return 0;

                case WM_KEYDOWN:
                    if (ctx !is null)
                    {
                        auto name = mapVirtualKey(wp);
                        if (name.length > 0)
                        {
                            KeyEvent ev;
                            ev.phase = KeyPhase.Down;
                            ev.key = name.idup;
                            ev.shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
                            ev.ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                            ev.alt = (GetKeyState(VK_MENU) & 0x8000) != 0;
                            if (ctx.app.key(ev))
                                renderAndPresent(ctx);
                        }
                    }
                    return 0;

                case WM_CHAR:
                    if (ctx !is null && wp >= 32 && wp < 127)
                    {
                        KeyEvent ev;
                        ev.phase = KeyPhase.Down;
                        char[1] ch = [cast(char) wp];
                        ev.key = ch[].idup;
                        if (ctx.app.key(ev))
                            renderAndPresent(ctx);
                    }
                    return 0;

                case WM_TIMER:
                    if (ctx !is null && ctx.app.theme.animating)
                        renderAndPresent(ctx);
                    return 0;

                case WM_DESTROY:
                    PostQuitMessage(0);
                    return 0;

                default:
                    return DefWindowProcW(hwnd, msg, wp, lp);
            }
        }
        catch (Throwable)
        {
            return 0;
        }
    }

    void requestWin32Quit() nothrow @trusted
    {
        if (g_ctx !is null && g_ctx.hwnd !is null)
            PostMessageW(g_ctx.hwnd, WM_CLOSE, 0, 0);
    }

    void runWin32DesktopWindow(
        ref DuiApp app,
        string title,
        uint winW = 1080,
        uint winH = 720,
        void delegate(float deltaY) @safe onWheel = null
    ) @trusted
    {
        HINSTANCE hInst = GetModuleHandleW(null);
        auto className = toUTF16z("DesktopToolingGrammatonActorShell");

        WNDCLASSEXW wc;
        wc.cbSize = WNDCLASSEXW.sizeof;
        wc.style = CS_HREDRAW | CS_VREDRAW;
        wc.lpfnWndProc = &wndProc;
        wc.hInstance = hInst;
        wc.hCursor = LoadCursorW(null, cast(LPCWSTR) IDC_ARROW);
        wc.lpszClassName = className;

        if (!RegisterClassExW(&wc))
        {
            stderr.writeln("actor-shell: RegisterClassExW failed");
            return;
        }

        auto cpu = new SoftwareBackend(winW, winH);
        app.dew.backend = cpu;

        HostContext ctx;
        ctx.app = &app;
        ctx.backend = cpu;
        ctx.onWheel = onWheel;
        g_ctx = &ctx;
        scope (exit) g_ctx = null;

        RECT adj = RECT(0, 0, cast(LONG) winW, cast(LONG) winH);
        AdjustWindowRect(&adj, WS_OVERLAPPEDWINDOW, FALSE);

        HWND hwnd = CreateWindowExW(
            0,
            className,
            toUTF16z(title),
            WS_OVERLAPPEDWINDOW | WS_VISIBLE,
            CW_USEDEFAULT, CW_USEDEFAULT,
            adj.right - adj.left,
            adj.bottom - adj.top,
            null,
            null,
            hInst,
            null
        );
        if (hwnd is null)
        {
            stderr.writeln("actor-shell: CreateWindowExW failed");
            return;
        }
        ctx.hwnd = hwnd;

        SetTimer(hwnd, 1, 16, null);
        scope (exit) KillTimer(hwnd, 1);

        syncClientSize(&ctx);
        syncTitlebarTheme(&ctx);
        renderAndPresent(&ctx);
        ShowWindow(hwnd, SW_SHOW);
        UpdateWindow(hwnd);

        MSG msg;
        while (GetMessageW(&msg, null, 0, 0) > 0)
        {
            TranslateMessage(&msg);
            DispatchMessageW(&msg);
        }
    }
}

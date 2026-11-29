#pragma once

#ifndef HXCPP_H
#include <hxcpp.h>
#endif

#include <SDL3/SDL.h>

namespace linc {
    namespace sdl {

        struct SDLSize {
            int w;
            int h;
        };

        struct SDLPoint {
            int x;
            int y;
        };

        struct SDLRenderConfig {
            int depth;
            int stencil;
            int antialiasing;
            int redBits;
            int greenBits;
            int blueBits;
            int alphaBits;
            float defaultClearR;
            float defaultClearG;
            float defaultClearB;
            float defaultClearA;
            int openglMajor;
            int openglMinor;
            int openglProfile; // GLES = 2
        };

        struct SDLNativePointers {
            SDL_Window* window;
            SDL_GLContext gl;
            SDL_Event* currentEvent;
            bool skipMouseEvents;
            bool skipKeyboardEvents;
            float minFrameTime;
        };

        // Initialization
        bool init();
        void bind();
        void quit();
        bool setHint(const char* name, const char* value);

        // Locale workaround
        extern void setLCNumericCLocale();

        // Video
        bool initSubSystem(Uint32 flags);
        void quitSubSystem(Uint32 flags);
        bool setVideoDriver(::String driver);
        ::String getError();
        ::String getCurrentVideoDriver();

        // Window management
        SDL_Window* createWindow(::String title, int x, int y, int width, int height, Uint32 flags);
        SDL_WindowID getWindowID(SDL_Window* window);
        void setWindowTitle(SDL_Window* window, const char* title);
        void setWindowBordered(SDL_Window* window, bool bordered);
        bool minimizeWindow(SDL_Window* window);
        bool maximizeWindow(SDL_Window* window);
        bool restoreWindow(SDL_Window* window);
        bool isWindowMaximized(SDL_Window* window);
        bool showWindowSystemMenu(SDL_Window* window, int x, int y);
        void setWindowHitRegions(SDL_Window* window, ::Array<Float> regions);
        int windowHitKindAt(SDL_Window* window, int x, int y);
        // Thickness, in window coordinates, of the edges that resize a borderless resizable window (0: none)
        void setWindowResizeBorder(SDL_Window* window, float border);
        void raiseWindow(SDL_Window* window);

        // Usable bounds (x, y, width, height) of the display the window is on
        bool getWindowDisplayUsableBounds(SDL_Window* window, ::Array<int> result);

        // Preferred locales of the user as BCP 47 tags, most wanted first
        ::Array<::String> getPreferredLocales();

        // Title bar of the window (macOS only: linc_sdl_window_mac.mm)
        void setWindowTitleBarStyle(SDL_Window* window, int style, float buttonsX, float buttonsY);
        ::String windowTitleBarDescribe(SDL_Window* window);
        ::String windowTitleBarCanMoveAt(SDL_Window* window, int x, int y);
        void windowHitRegionsChanged(SDL_Window* window);
        void setWindowDragsHandledByApp(SDL_Window* window, bool handled);
        // The window is about to be destroyed: what is kept for its title bar is dropped
        void forgetWindowTitleBar(SDL_Window* window);
        // A tool window: not in the Window menu, not cycled through (cmd-`)
        void setWindowUtilityMac(SDL_Window* window);
        // After SDL showed a window: its level when it stays on top, and (orderFront) above the others without the keyboard
        void windowShownMac(SDL_Window* window, bool orderFront);
        // See windowIdAtGlobalPoint
        int windowIdAtGlobalPointMac(float x, float y, ::Array<int> candidates);
        int windowOcclusionVisible(SDL_Window* window);
        int windowIsInFullscreenSpace(SDL_Window* window);
        ::String windowLayerDescribe(SDL_Window* window);

        // Phase of the scroll events (macOS only: linc_sdl_scroll_mac.mm)
        bool installScrollPhaseMonitor();
        int takeScrollPhase(float x, float y);
        int takeLoneScrollPhase();
        void flushScrollPhases();
        bool scrollPhaseTestPost(SDL_Window* window, int phase, int momentumPhase, int deltaX, int deltaY, bool pixels);
        int scrollPhaseTestDelivered();

        // System preferences
        int getSystemTheme();

        // Native menu bar (macOS only: linc_sdl_menu_mac.mm)
        typedef ::cpp::Function < int(int) > InternalMenuValidateCallback;
        typedef ::cpp::Function < void(int) > InternalMenuActionCallback;
        typedef ::cpp::Function < void() > InternalMenuWillOpenCallback;
        void setMenuCallbacks(InternalMenuValidateCallback validate, InternalMenuActionCallback action, InternalMenuWillOpenCallback willOpen);
        void menuBarBegin();
        int menuBarAddItem(int parent, int kind, ::String title, ::String key, int modifiers, int role, int id, bool enabled, bool checked);
        void menuBarCommit();
        int takeMenuKeyEquivalent(SDL_Event* event);
        void clearMenuKeyEquivalents();
        bool menuBarPerformItem(int id);
        int menuBarItemState(int id);
        ::String menuBarDescribe();
        int menuBarTestKeyEquivalent(::String chars, int modifiers, int timestamp);
        void dockMenuBegin();
        int dockMenuAddItem(int parent, int kind, ::String title, ::String key, int modifiers, int role, int id, bool enabled, bool checked);
        void dockMenuCommit();
        ::String dockMenuDescribe();
        bool dockMenuPerformItem(int id);

        // System settings (macOS: linc_sdl_system_mac.mm; autoHideScrollbars
        // also on Windows: linc_sdl_system_windows.cpp)
        bool autoHideScrollbars();
        int autoHideScrollbarsChangeCount();
        void postScrollerStyleChange();

        // File dialogs (polled by id from the main loop)
        int showFileDialog(SDL_Window* window, int type, ::String title, ::String accept, ::String location, ::Array<::String> filters, bool many);
        int fileDialogStatus(int id);
        ::Array<::String> fileDialogPaths(int id);
        ::String fileDialogError(int id);
        void releaseFileDialog(int id);
        bool setWindowFullscreenMode(SDL_Window* window, const SDL_DisplayMode* mode);
        bool setWindowFullscreen(SDL_Window* window, bool fullscreen);
        bool showCursor();
        bool hideCursor();
        int getKeyFromScancode(int scancode);
        bool getWindowSize(SDL_Window* window, SDLSize* size);
        bool getWindowSizeInPixels(SDL_Window* window, SDLSize* size);
        bool getWindowPosition(SDL_Window* window, SDLPoint* position);
        const SDL_DisplayMode* getWindowFullscreenMode(SDL_Window* window);
        const SDL_DisplayMode* getDesktopDisplayMode(SDL_DisplayID displayID);
        SDL_DisplayID getPrimaryDisplay();
        SDL_DisplayID getDisplayForWindow(SDL_Window* window);
        bool getWindowFlags(SDL_Window* window, SDL_WindowFlags* flags);
        float getWindowPixelDensity(SDL_Window* window);
        float getWindowDisplayScale(SDL_Window* window);

        // Windows only (no-op elsewhere): keep the logical window size when its DPI changes
        bool installDpiChangeHandler(SDL_Window* window);
        void uninstallDpiChangeHandler();
        void setDpiChangeHandlerBypass(bool bypass);

        // Windows only (false elsewhere): the shadow and rounded corners of the system around a borderless window
        bool setWindowBorderlessShadow(SDL_Window* window, bool shadow);

        // More windows than the main one (desktop)
        SDL_Window* createExtraWindow(::String title, int x, int y, int width, int height, Uint32 flags, bool utility, bool alwaysOnTop, bool focusable, bool transparent, SDL_Window* parent);
        void destroyExtraWindow(SDL_Window* window);
        bool setWindowParent(SDL_Window* window, SDL_Window* parent);
        bool showWindow(SDL_Window* window, bool activate);
        bool hideWindow(SDL_Window* window);
        bool setWindowPosition(SDL_Window* window, int x, int y);
        bool setWindowSize(SDL_Window* window, int width, int height);
        bool setWindowMinimumSize(SDL_Window* window, int width, int height);
        bool syncWindow(SDL_Window* window);
        // Bits: 1 hidden, 2 minimized, 4 maximized, 8 has the keyboard, 16 fullscreen, 32 occluded
        int windowState(SDL_Window* window);
        // SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE: turned off (false) while the app has more windows, put back (true) after
        void setQuitOnLastWindowClose(bool enabled);
        bool quitOnLastWindowCloseWanted();
        // Pointer position on the desktop, written as x, y
        void getGlobalMouseState(::Array<Float> result);
        bool captureMouse(bool enabled);
        // For each display: x, y, width, height of its usable bounds, then its content scale
        int getDisplays(::Array<Float> result);
        // Id of the window in front at a point of the desktop among the candidates: 0 none, -1 the system does not tell
        int windowIdAtGlobalPoint(float x, float y, ::Array<int> candidates);

        // OpenGL
        bool GL_SetAttribute(int attr, int value);
        SDL_GLContext GL_CreateContext(SDL_Window* window);
        SDL_GLContext GL_GetCurrentContext();
        int GL_GetAttribute(int attr);
        bool GL_MakeCurrent(SDL_Window* window, SDL_GLContext context);
        bool GL_SwapWindow(SDL_Window* window);
        bool GL_SetSwapInterval(int interval);
        void GL_DestroyContext(SDL_GLContext context);

        // Timer
        Uint64 getTicks();
        void delay(Uint32 ms);

        // Events
        bool pollEvent(SDL_Event* event);
        bool waitEventTimeout(int timeoutMs);
        void initWakeEvent();
        bool pushWakeEvent();
        bool isWakeEvent(SDL_Event* event);
        void pumpEvents();

        // Joystick/Gamepad
        int getNumJoysticks();
        bool isGamepad(SDL_JoystickID instance_id);
        SDL_Joystick* openJoystick(SDL_JoystickID instance_id);
        void closeJoystick(SDL_Joystick* joystick);
        SDL_Gamepad* openGamepad(SDL_JoystickID instance_id);
        void closeGamepad(SDL_Gamepad* gamepad);
        const char* getGamepadNameForID(SDL_JoystickID instance_id);
        const char* getJoystickNameForID(SDL_JoystickID instance_id);
        bool gamepadHasRumble(SDL_Gamepad* gamepad);
        bool rumbleGamepad(SDL_Gamepad* gamepad, Uint16 low_frequency_rumble, Uint16 high_frequency_rumble, Uint32 duration_ms);
        bool setGamepadSensorEnabled(SDL_Gamepad* gamepad, int type, bool enabled);
        SDL_JoystickID getJoystickID(SDL_Joystick* joystick);

        // Display
        float getDisplayContentScale(SDL_DisplayID displayID);
        void getDisplayUsableBounds(SDL_DisplayID displayID, SDL_Rect* rect);
        float getWindowRefreshRate(SDL_Window* window);

        // Metal layer of the window (macOS and iOS: linc_sdl_metal_layer.mm)
        int setWindowMaxDrawables(SDL_Window* window, int count);

        // Event handlers
        #if (defined(SDL_PLATFORM_IOS) || defined(SDL_PLATFORM_TVOS))
        typedef ::cpp::Function < void() > InternaliOSAnimationCallback;
        bool setiOSAnimationCallback(SDL_Window* window, InternaliOSAnimationCallback callback);
        #endif

        typedef ::cpp::Function < int(::cpp::Pointer<SDL_Event>) > InternalEventWatcherCallback;
        bool setEventWatch(SDL_Window* window, InternalEventWatcherCallback eventWatcher);

        // Called during a live resize of the window (desktop), when SDL asks
        // the app to draw from its event watchers: the main loop is held by
        // the system meanwhile
        typedef ::cpp::Function < void() > InternalLiveResizeCallback;
        bool setLiveResizeCallback(SDL_Window* window, InternalLiveResizeCallback callback);

        // Base path
        ::String getBasePath();

        // Text input
        void startTextInput(SDL_Window* window);
        void stopTextInput(SDL_Window* window);
        void setTextInputArea(SDL_Window* window, const SDL_Rect* rect, int cursor);

        // IO operations
        SDL_IOStream* ioFromFile(const char* file, const char* mode);
        SDL_IOStream* ioFromMem(::Array<unsigned char> mem, size_t size);
        size_t ioRead(SDL_IOStream* context, ::Array<unsigned char> dest, size_t size);
        size_t ioWrite(SDL_IOStream* context, ::Array<unsigned char> src, size_t size);
        Sint64 ioSeek(SDL_IOStream* context, Sint64 offset, int whence);
        Sint64 ioTell(SDL_IOStream* context);
        bool ioClose(SDL_IOStream* context);

        // Path operations
        ::String getPrefPath(const char* org, const char* app);

        // Clipboard
        bool hasClipboardText();
        ::String getClipboardText();
        bool setClipboardText(const char* text);
        bool openURL(const char* url);
        ::String getPlatform();

        bool byteOrderIsBigEndian();
        SDL_Surface* createRGBSurfaceFrom(::Array<unsigned char> pixels, int width, int height, int depth, int pitch, Uint32 rmask, Uint32 gmask, Uint32 bmask, Uint32 amask);
        void freeSurface(SDL_Surface* surface);
    }
}
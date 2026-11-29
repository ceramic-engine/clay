#include <hxcpp.h>
#include "./linc_sdl.h"

#include <locale.h>
#include <map>
#include <vector>
#include <string>

#if defined(SDL_PLATFORM_WINDOWS)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

#if (defined(SDL_PLATFORM_IOS) || defined(SDL_PLATFORM_TVOS))
#include <stdio.h>
#include <SDL3/SDL_main.h>

extern "C" const char *hxRunLibrary();
extern "C" void hxcpp_set_top_of_stack();

extern "C" int main(int argc, char *argv[]) {

    hxcpp_set_top_of_stack();

    const char *err = NULL;
    err = hxRunLibrary();

    if (err) {
        printf(" Error %s\n", err );
        return -1;
    }

    return 0;
}
#endif

#if defined(LINC_SDL_WITH_SDL_MAIN)
#include <SDL3/SDL_main.h>

    extern "C" { void hxcpp_main(); }
    extern "C" __attribute__((visibility("default"))) int SDL_main(int argc, char** argv);
    extern "C" int main(int argc, char *argv[]) {

        #if !defined(LINC_SDL_NO_HXCPP_MAIN_CALL)
            SDL_Log("Calling hxcpp_main() from SDL_main!");
            hxcpp_main();
        #endif

        #if !defined(LINC_SDL_NO_EXIT_CALL)
            SDL_Log("Calling exit() from SDL_main!");
            exit(0);
        #endif

        return 0;
    }

#endif

namespace linc {
    namespace sdl {

        bool init() {
            return SDL_Init(0);
        }

        void bind() {
            // placeholder
        }

        void quit() {
            SDL_Quit();
        }

        bool setHint(const char* name, const char* value) {
            return SDL_SetHint(name, value);
        }

        void setLCNumericCLocale() {
            setlocale(LC_NUMERIC, "C");
        }

        bool initSubSystem(Uint32 flags) {
            return SDL_InitSubSystem(flags);
        }

        void quitSubSystem(Uint32 flags) {
            SDL_QuitSubSystem(flags);
        }

        bool setVideoDriver(::String driver) {
            return SDL_SetHint(SDL_HINT_VIDEO_DRIVER, driver.utf8_str());
        }

        ::String getError() {
            const char* err = SDL_GetError();
            ::String result = err ? ::String(err) : ::String("");
            return result;
        }

        ::String getCurrentVideoDriver() {
            const char* driver = SDL_GetCurrentVideoDriver();
            ::String result = driver ? ::String(driver) : ::String("");
            return result;
        }

        SDL_Window* createWindow(::String title, int x, int y, int width, int height, Uint32 flags) {
            SDL_PropertiesID props = SDL_CreateProperties();

            SDL_SetStringProperty(props, SDL_PROP_WINDOW_CREATE_TITLE_STRING, title.utf8_str());
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_X_NUMBER, x);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_Y_NUMBER, y);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, width);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, height);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_FLAGS_NUMBER, flags);

            SDL_Window* window = SDL_CreateWindowWithProperties(props);
            SDL_DestroyProperties(props);

            return window;
        }

        SDL_WindowID getWindowID(SDL_Window* window) {
            return SDL_GetWindowID(window);
        }

        void setWindowTitle(SDL_Window* window, const char* title) {
            SDL_SetWindowTitle(window, title);
        }

        bool minimizeWindow(SDL_Window* window) {
            return SDL_MinimizeWindow(window);
        }

        bool maximizeWindow(SDL_Window* window) {
            return SDL_MaximizeWindow(window);
        }

        bool restoreWindow(SDL_Window* window) {
            return SDL_RestoreWindow(window);
        }

        bool isWindowMaximized(SDL_Window* window) {
            return (SDL_GetWindowFlags(window) & SDL_WINDOW_MAXIMIZED) != 0;
        }

        bool showWindowSystemMenu(SDL_Window* window, int x, int y) {
            return SDL_ShowWindowSystemMenu(window, x, y);
        }

        // Window hit regions: flat (x, y, width, height, SDL_HitTestResult)
        // in window coordinates, the last matching region wins. Each window
        // has its own regions and its own resize border (an app can have
        // more windows than the main one). SDL may call the hit test from
        // another thread (Windows), hence the mutex.
        struct WindowHitState {
            std::vector<float> regions;

            // Thickness of the edges that resize a borderless resizable
            // window, in window coordinates (0: none). A borderless window
            // has no border of the system left to resize it from.
            float resizeBorder = 0;

            // True while the app moves the window itself from its draggable
            // regions (macOS overlay title bar, see linc_sdl_window_mac.mm):
            // SDL is then told those regions are normal, else it would drop
            // the mouse moves over them (the hover of a control would never
            // end) and arm its own window drag
            bool dragsHandledByApp = false;
        };

        static std::map<SDL_Window*, WindowHitState> hitStates;
        static SDL_Mutex* hitRegionsMutex = NULL;

        static void ensureHitRegionsMutex() {
            if (hitRegionsMutex == NULL) {
                hitRegionsMutex = SDL_CreateMutex();
            }
        }

        void setWindowDragsHandledByApp(SDL_Window* window, bool handled) {
            ensureHitRegionsMutex();
            SDL_LockMutex(hitRegionsMutex);
            std::map<SDL_Window*, WindowHitState>::iterator it = hitStates.find(window);
            if (it != hitStates.end()) {
                it->second.dragsHandledByApp = handled;
            }
            else if (handled) {
                hitStates[window].dragsHandledByApp = true;
            }
            SDL_UnlockMutex(hitRegionsMutex);
        }

        // The kind of the region at `area`, the last matching region wins.
        // Called with the mutex held.
        static SDL_HitTestResult hitKindAt(const WindowHitState& state, const SDL_Point* area) {
            const std::vector<float>& hitRegions = state.regions;
            for (int i = (int)hitRegions.size() - 5; i >= 0; i -= 5) {
                float x = hitRegions[i];
                float y = hitRegions[i + 1];
                if (area->x >= x && area->x < x + hitRegions[i + 2] && area->y >= y && area->y < y + hitRegions[i + 3]) {
                    return (SDL_HitTestResult)(int)hitRegions[i + 4];
                }
            }
            return SDL_HITTEST_NORMAL;
        }

        // The resize kind of the edge or corner of the window at `area`, or
        // SDL_HITTEST_NORMAL away from them (and for a window that is not
        // resizable, maximized or fullscreen)
        static SDL_HitTestResult resizeBorderKindAt(SDL_Window* window, float border, const SDL_Point* area) {
            if (border <= 0) return SDL_HITTEST_NORMAL;
            const SDL_WindowFlags flags = SDL_GetWindowFlags(window);
            if ((flags & SDL_WINDOW_RESIZABLE) == 0 || (flags & (SDL_WINDOW_MAXIMIZED | SDL_WINDOW_FULLSCREEN | SDL_WINDOW_BORDERLESS)) != SDL_WINDOW_BORDERLESS) {
                return SDL_HITTEST_NORMAL;
            }
            int w = 0, h = 0;
            if (!SDL_GetWindowSize(window, &w, &h)) return SDL_HITTEST_NORMAL;
            const bool left = area->x < border;
            const bool right = area->x >= w - border;
            const bool top = area->y < border;
            const bool bottom = area->y >= h - border;
            if (!left && !right && !top && !bottom) return SDL_HITTEST_NORMAL;
            // Corners reach twice as far along the edges
            const float corner = border * 2;
            const bool nearLeft = area->x < corner;
            const bool nearRight = area->x >= w - corner;
            const bool nearTop = area->y < corner;
            const bool nearBottom = area->y >= h - corner;
            if (nearTop && nearLeft) return SDL_HITTEST_RESIZE_TOPLEFT;
            if (nearTop && nearRight) return SDL_HITTEST_RESIZE_TOPRIGHT;
            if (nearBottom && nearLeft) return SDL_HITTEST_RESIZE_BOTTOMLEFT;
            if (nearBottom && nearRight) return SDL_HITTEST_RESIZE_BOTTOMRIGHT;
            if (top) return SDL_HITTEST_RESIZE_TOP;
            if (bottom) return SDL_HITTEST_RESIZE_BOTTOM;
            if (left) return SDL_HITTEST_RESIZE_LEFT;
            return SDL_HITTEST_RESIZE_RIGHT;
        }

        static SDL_HitTestResult SDLCALL hitTestCallback(SDL_Window* window, const SDL_Point* area, void* data) {
            // The state of the window is copied out under the mutex: the
            // calls to SDL below are made without it
            float border = 0;
            bool dragsHandledByApp = false;
            SDL_HitTestResult result = SDL_HITTEST_NORMAL;
            SDL_LockMutex(hitRegionsMutex);
            std::map<SDL_Window*, WindowHitState>::iterator it = hitStates.find(window);
            if (it != hitStates.end()) {
                border = it->second.resizeBorder;
                dragsHandledByApp = it->second.dragsHandledByApp;
                result = hitKindAt(it->second, area);
            }
            SDL_UnlockMutex(hitRegionsMutex);
            SDL_HitTestResult edge = resizeBorderKindAt(window, border, area);
            if (edge != SDL_HITTEST_NORMAL) {
                return edge;
            }
            if (result == SDL_HITTEST_DRAGGABLE && dragsHandledByApp) {
                return SDL_HITTEST_NORMAL;
            }
            return result;
        }

        void setWindowHitRegions(SDL_Window* window, ::Array<Float> regions) {
            ensureHitRegionsMutex();
            int count = regions != null() ? regions->length : 0;
            SDL_LockMutex(hitRegionsMutex);
            WindowHitState& state = hitStates[window];
            state.regions.clear();
            for (int i = 0; i + 4 < count; i += 5) {
                for (int k = 0; k < 5; k++) {
                    state.regions.push_back((float)regions[i + k]);
                }
            }
            bool none = state.regions.empty() && state.resizeBorder <= 0;
            SDL_UnlockMutex(hitRegionsMutex);
            SDL_SetWindowHitTest(window, none ? NULL : hitTestCallback, NULL);
            #if defined(__APPLE__) && !TARGET_OS_IPHONE
            // The overlay title bar moves the window from the regions
            windowHitRegionsChanged(window);
            #endif
        }

        void setWindowResizeBorder(SDL_Window* window, float border) {
            ensureHitRegionsMutex();
            SDL_LockMutex(hitRegionsMutex);
            WindowHitState& state = hitStates[window];
            state.resizeBorder = border;
            bool none = state.regions.empty() && border <= 0;
            SDL_UnlockMutex(hitRegionsMutex);
            SDL_SetWindowHitTest(window, none ? NULL : hitTestCallback, NULL);
        }

        // The kind of the hit region at a point in window coordinates, the
        // way the hit test answers SDL, or -1 when no region is set
        int windowHitKindAt(SDL_Window* window, int x, int y) {
            if (hitRegionsMutex == NULL) {
                return -1;
            }
            int result = -1;
            SDL_LockMutex(hitRegionsMutex);
            std::map<SDL_Window*, WindowHitState>::iterator it = hitStates.find(window);
            if (it != hitStates.end() && !it->second.regions.empty()) {
                SDL_Point point = { x, y };
                result = (int)hitKindAt(it->second, &point);
            }
            SDL_UnlockMutex(hitRegionsMutex);
            return result;
        }

        // The window is about to be destroyed: its hit test is removed
        // first, so that SDL no longer calls it, then its state is dropped
        static void forgetWindowHitState(SDL_Window* window) {
            if (hitRegionsMutex == NULL) {
                return;
            }
            SDL_SetWindowHitTest(window, NULL, NULL);
            SDL_LockMutex(hitRegionsMutex);
            hitStates.erase(window);
            SDL_UnlockMutex(hitRegionsMutex);
        }

        void raiseWindow(SDL_Window* window) {
            SDL_RaiseWindow(window);
        }

        int getSystemTheme() {
            return (int)SDL_GetSystemTheme();
        }

        // Usable bounds of the display the window is on (without the menu
        // bar, the dock or the task bar), in desktop coordinates, written as
        // x, y, width, height. Returns false when the system does not tell.
        bool getWindowDisplayUsableBounds(SDL_Window* window, ::Array<int> result) {
            if (window == NULL || result == null()) {
                return false;
            }
            SDL_DisplayID display = SDL_GetDisplayForWindow(window);
            SDL_Rect rect;
            if (display == 0 || !SDL_GetDisplayUsableBounds(display, &rect)) {
                return false;
            }
            result[0] = rect.x;
            result[1] = rect.y;
            result[2] = rect.w;
            result[3] = rect.h;
            return true;
        }

        // Preferred locales of the user (SDL_GetPreferredLocales) as BCP 47
        // tags: the language, then the country when SDL gives one ("fr-FR",
        // "en"), most wanted first. Empty when the system does not tell.
        ::Array<::String> getPreferredLocales() {
            ::Array<::String> result = ::Array_obj<::String>::__new(0, 0);
            int count = 0;
            SDL_Locale** locales = SDL_GetPreferredLocales(&count);
            if (locales != NULL) {
                for (int i = 0; i < count; i++) {
                    if (locales[i] == NULL || locales[i]->language == NULL || locales[i]->language[0] == 0) {
                        continue;
                    }
                    std::string tag(locales[i]->language);
                    if (locales[i]->country != NULL && locales[i]->country[0] != 0) {
                        tag += "-";
                        tag += locales[i]->country;
                    }
                    result->push(::String::create(tag.c_str()));
                }
                SDL_free(locales);
            }
            return result;
        }

        // File dialogs. SDL may run the callback on another thread (Windows,
        // the Linux portal) or later (macOS sheets), so each dialog keeps its
        // result here, guarded by a mutex, until the main loop polls it by id.
        // The filters must stay valid until the callback runs.
        struct FileDialogState {
            int id;
            int status; // 0 pending, 1 accepted, 2 cancelled, 3 failed
            std::vector<std::string> paths;
            std::string error;
            std::vector<std::string> filterStrings;
            std::vector<SDL_DialogFileFilter> filters;
        };

        static std::vector<FileDialogState*> fileDialogs;
        static SDL_Mutex* fileDialogsMutex = NULL;
        static int nextFileDialogId = 1;

        static FileDialogState* findFileDialog(int id) {
            for (size_t i = 0; i < fileDialogs.size(); i++) {
                if (fileDialogs[i]->id == id) return fileDialogs[i];
            }
            return NULL;
        }

        static void SDLCALL fileDialogCallback(void* userdata, const char* const* filelist, int filter) {
            int id = (int)(intptr_t)userdata;
            SDL_LockMutex(fileDialogsMutex);
            FileDialogState* state = findFileDialog(id);
            if (state != NULL) {
                if (filelist == NULL) {
                    const char* err = SDL_GetError();
                    state->error = err ? err : "";
                    state->status = 3;
                }
                else if (*filelist == NULL) {
                    state->status = 2;
                }
                else {
                    for (const char* const* file = filelist; *file != NULL; file++) {
                        state->paths.push_back(*file);
                    }
                    state->status = 1;
                }
            }
            SDL_UnlockMutex(fileDialogsMutex);
        }

        int showFileDialog(SDL_Window* window, int type, ::String title, ::String accept, ::String location, ::Array<::String> filters, bool many) {
            if (fileDialogsMutex == NULL) {
                fileDialogsMutex = SDL_CreateMutex();
            }
            FileDialogState* state = new FileDialogState();
            state->status = 0;
            int count = filters != null() ? filters->length : 0;
            for (int i = 0; i + 1 < count; i += 2) {
                ::String name = filters[i];
                ::String pattern = filters[i + 1];
                state->filterStrings.push_back(name != null() ? name.utf8_str() : "");
                state->filterStrings.push_back(pattern != null() ? pattern.utf8_str() : "");
            }
            // Pointers into filterStrings, which no longer changes
            for (size_t i = 0; i + 1 < state->filterStrings.size(); i += 2) {
                SDL_DialogFileFilter filter;
                filter.name = state->filterStrings[i].c_str();
                filter.pattern = state->filterStrings[i + 1].c_str();
                state->filters.push_back(filter);
            }
            SDL_LockMutex(fileDialogsMutex);
            int id = nextFileDialogId++;
            state->id = id;
            fileDialogs.push_back(state);
            SDL_UnlockMutex(fileDialogsMutex);

            SDL_PropertiesID props = SDL_CreateProperties();
            if (!state->filters.empty()) {
                SDL_SetPointerProperty(props, SDL_PROP_FILE_DIALOG_FILTERS_POINTER, state->filters.data());
                SDL_SetNumberProperty(props, SDL_PROP_FILE_DIALOG_NFILTERS_NUMBER, (Sint64)state->filters.size());
            }
            if (window != NULL) {
                SDL_SetPointerProperty(props, SDL_PROP_FILE_DIALOG_WINDOW_POINTER, window);
            }
            if (location != null() && location.length > 0) {
                SDL_SetStringProperty(props, SDL_PROP_FILE_DIALOG_LOCATION_STRING, location.utf8_str());
            }
            if (title != null() && title.length > 0) {
                SDL_SetStringProperty(props, SDL_PROP_FILE_DIALOG_TITLE_STRING, title.utf8_str());
            }
            if (accept != null() && accept.length > 0) {
                SDL_SetStringProperty(props, SDL_PROP_FILE_DIALOG_ACCEPT_STRING, accept.utf8_str());
            }
            SDL_SetBooleanProperty(props, SDL_PROP_FILE_DIALOG_MANY_BOOLEAN, many);
            SDL_ShowFileDialogWithProperties((SDL_FileDialogType)type, fileDialogCallback, (void*)(intptr_t)id, props);
            SDL_DestroyProperties(props);
            return id;
        }

        int fileDialogStatus(int id) {
            if (fileDialogsMutex == NULL) return -1;
            SDL_LockMutex(fileDialogsMutex);
            FileDialogState* state = findFileDialog(id);
            int status = state != NULL ? state->status : -1;
            SDL_UnlockMutex(fileDialogsMutex);
            return status;
        }

        ::Array<::String> fileDialogPaths(int id) {
            ::Array<::String> result = ::Array_obj<::String>::__new(0, 0);
            if (fileDialogsMutex == NULL) return result;
            SDL_LockMutex(fileDialogsMutex);
            FileDialogState* state = findFileDialog(id);
            if (state != NULL) {
                for (size_t i = 0; i < state->paths.size(); i++) {
                    result->push(::String::create(state->paths[i].c_str()));
                }
            }
            SDL_UnlockMutex(fileDialogsMutex);
            return result;
        }

        ::String fileDialogError(int id) {
            ::String result = ::String("");
            if (fileDialogsMutex == NULL) return result;
            SDL_LockMutex(fileDialogsMutex);
            FileDialogState* state = findFileDialog(id);
            if (state != NULL) {
                result = ::String::create(state->error.c_str());
            }
            SDL_UnlockMutex(fileDialogsMutex);
            return result;
        }

        void releaseFileDialog(int id) {
            if (fileDialogsMutex == NULL) return;
            SDL_LockMutex(fileDialogsMutex);
            for (size_t i = 0; i < fileDialogs.size(); i++) {
                if (fileDialogs[i]->id == id) {
                    // A pending dialog keeps its state: its callback still writes to it
                    if (fileDialogs[i]->status != 0) {
                        delete fileDialogs[i];
                        fileDialogs.erase(fileDialogs.begin() + i);
                    }
                    break;
                }
            }
            SDL_UnlockMutex(fileDialogsMutex);
        }

        void setWindowBordered(SDL_Window* window, bool bordered) {
            SDL_SetWindowBordered(window, bordered);
        }

        bool setWindowFullscreenMode(SDL_Window* window, const SDL_DisplayMode* mode) {
            return SDL_SetWindowFullscreenMode(window, mode);
        }

        bool setWindowFullscreen(SDL_Window* window, bool fullscreen) {
            return SDL_SetWindowFullscreen(window, fullscreen);
        }

        bool showCursor() {
            return SDL_ShowCursor();
        }

        bool hideCursor() {
            return SDL_HideCursor();
        }

        int getKeyFromScancode(int scancode) {
            // Key produced by this physical key with the current keyboard layout, no modifier
            return (int)SDL_GetKeyFromScancode((SDL_Scancode)scancode, SDL_KMOD_NONE, false);
        }

        bool getWindowPosition(SDL_Window* window, SDLPoint* position) {
            int x = 0;
            int y = 0;
            bool result = SDL_GetWindowPosition(window, &x, &y);
            position->x = x;
            position->y = y;
            return result;
        }

        const SDL_DisplayMode* getWindowFullscreenMode(SDL_Window* window) {
            return SDL_GetWindowFullscreenMode(window);
        }

        const SDL_DisplayMode* getDesktopDisplayMode(SDL_DisplayID displayID) {
            return SDL_GetDesktopDisplayMode(displayID);
        }

        SDL_DisplayID getPrimaryDisplay() {
            return SDL_GetPrimaryDisplay();
        }

        SDL_DisplayID getDisplayForWindow(SDL_Window* window) {
            return SDL_GetDisplayForWindow(window);
        }

        bool getWindowFlags(SDL_Window* window, SDL_WindowFlags* flags) {
            *flags = SDL_GetWindowFlags(window);
            return true;
        }

        float getWindowPixelDensity(SDL_Window* window) {
            return SDL_GetWindowPixelDensity(window);
        }

        float getWindowDisplayScale(SDL_Window* window) {
            return SDL_GetWindowDisplayScale(window);
        }

        #if defined(SDL_PLATFORM_WINDOWS)

        typedef UINT (WINAPI *GetDpiForWindowFunc)(HWND);
        typedef HRESULT (WINAPI *GetDpiForMonitorFunc)(HMONITOR, int, UINT*, UINT*);

        // One per window whose procedure was replaced (an app can have more
        // windows than the main one)
        struct DpiState {
            SDL_Window* window;
            HWND hwnd;
            WNDPROC prevWndProc;
            UINT current;
            // Client size in logical units (pixels at 96 DPI), as of the last resize at a stable DPI
            double logicalWidth;
            double logicalHeight;
        };

        // Only touched on the thread of the windows (the main thread)
        static std::vector<DpiState*> dpiStates;
        static GetDpiForWindowFunc dpiGetDpiForWindow = NULL;
        static GetDpiForMonitorFunc dpiGetDpiForMonitor = NULL;
        static bool dpiBypass = false;

        static DpiState* dpiStateOf(HWND hwnd) {
            for (size_t i = 0; i < dpiStates.size(); i++) {
                if (dpiStates[i]->hwnd == hwnd) return dpiStates[i];
            }
            return NULL;
        }

        // Resize the window so that its client area has exactly the given size in pixels
        static void dpiSetClientSize(HWND hwnd, int x, int y, int clientWidth, int clientHeight) {
            for (int attempt = 0; attempt < 2; attempt++) {
                RECT windowRect, clientRect;
                GetWindowRect(hwnd, &windowRect);
                GetClientRect(hwnd, &clientRect);
                const int frameWidth = (windowRect.right - windowRect.left) - clientRect.right;
                const int frameHeight = (windowRect.bottom - windowRect.top) - clientRect.bottom;
                if (attempt > 0 && clientRect.right == clientWidth && clientRect.bottom == clientHeight) {
                    return;
                }
                SetWindowPos(
                    hwnd, NULL,
                    x, y,
                    clientWidth + frameWidth, clientHeight + frameHeight,
                    SWP_NOZORDER | SWP_NOACTIVATE | (attempt > 0 ? SWP_NOMOVE : 0)
                );
            }
        }

        // Whether the window and its monitor both use the DPI we were last notified about
        static bool dpiIsStable(const DpiState* state) {
            if (dpiGetDpiForWindow(state->hwnd) != state->current) return false;
            UINT dpiX = 0, dpiY = 0;
            HMONITOR monitor = MonitorFromWindow(state->hwnd, MONITOR_DEFAULTTONEAREST);
            if (monitor == NULL || dpiGetDpiForMonitor(monitor, 0 /* MDT_EFFECTIVE_DPI */, &dpiX, &dpiY) != S_OK) return false;
            return dpiX == state->current;
        }

        static LRESULT CALLBACK dpiWndProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
            DpiState* state = dpiStateOf(hwnd);
            if (state == NULL) {
                // Not expected: the procedure is put back before the state is dropped
                return DefWindowProc(hwnd, msg, wParam, lParam);
            }
            if (msg == WM_SIZE) {
                // Track the logical client size, but only when the DPI is stable
                // (Windows may resize the window before notifying a DPI change)
                const int width = LOWORD(lParam);
                const int height = HIWORD(lParam);
                if (wParam != SIZE_MINIMIZED && width > 0 && height > 0 && dpiIsStable(state)) {
                    state->logicalWidth = width * 96.0 / state->current;
                    state->logicalHeight = height * 96.0 / state->current;
                }
            }
            else if (msg == WM_DPICHANGED) {
                const UINT newDpi = HIWORD(wParam);
                state->current = newDpi;

                if (!dpiBypass && newDpi != 0 && state->logicalWidth > 0 && state->logicalHeight > 0 &&
                    !IsZoomed(hwnd) && (SDL_GetWindowFlags(state->window) & SDL_WINDOW_FULLSCREEN) == 0) {
                    // Keep the logical client size on the new DPI (SDL would keep the size in pixels),
                    // at the position suggested by Windows (which keeps the window on the new display)
                    const RECT* suggested = (const RECT*)lParam;
                    dpiSetClientSize(
                        hwnd,
                        suggested->left, suggested->top,
                        (int)(state->logicalWidth * newDpi / 96.0 + 0.5),
                        (int)(state->logicalHeight * newDpi / 96.0 + 0.5)
                    );
                    return 0;
                }
            }
            // The procedure is read before the call: the call may destroy the window
            WNDPROC prev = state->prevWndProc;
            return CallWindowProc(prev, hwnd, msg, wParam, lParam);
        }

        bool installDpiChangeHandler(SDL_Window* window) {
            HWND hwnd = (HWND)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_WIN32_HWND_POINTER, NULL);
            if (hwnd == NULL) return false;
            if (dpiStateOf(hwnd) != NULL) return false;
            // Windows 10 1607+ functions, loaded dynamically
            if (dpiGetDpiForWindow == NULL || dpiGetDpiForMonitor == NULL) {
                HMODULE user32 = GetModuleHandleW(L"user32.dll");
                if (user32 == NULL) return false;
                dpiGetDpiForWindow = (GetDpiForWindowFunc)GetProcAddress(user32, "GetDpiForWindow");
                if (dpiGetDpiForWindow == NULL) return false;
                HMODULE shcore = LoadLibraryW(L"shcore.dll");
                if (shcore == NULL) return false;
                dpiGetDpiForMonitor = (GetDpiForMonitorFunc)GetProcAddress(shcore, "GetDpiForMonitor");
                if (dpiGetDpiForMonitor == NULL) return false;
            }
            WNDPROC prevWndProc = (WNDPROC)GetWindowLongPtr(hwnd, GWLP_WNDPROC);
            if (prevWndProc == NULL) return false;
            UINT current = dpiGetDpiForWindow(hwnd);
            if (current == 0) return false;
            RECT clientRect;
            GetClientRect(hwnd, &clientRect);
            DpiState* state = new DpiState();
            state->window = window;
            state->hwnd = hwnd;
            state->prevWndProc = prevWndProc;
            state->current = current;
            state->logicalWidth = clientRect.right * 96.0 / current;
            state->logicalHeight = clientRect.bottom * 96.0 / current;
            dpiStates.push_back(state);
            SetWindowLongPtr(hwnd, GWLP_WNDPROC, (LONG_PTR)dpiWndProc);
            return true;
        }

        // Puts back the procedure of one window (before it is destroyed)
        static void uninstallDpiChangeHandlerOf(SDL_Window* window) {
            for (size_t i = 0; i < dpiStates.size(); i++) {
                DpiState* state = dpiStates[i];
                if (state->window == window) {
                    SetWindowLongPtr(state->hwnd, GWLP_WNDPROC, (LONG_PTR)state->prevWndProc);
                    dpiStates.erase(dpiStates.begin() + i);
                    delete state;
                    return;
                }
            }
        }

        void uninstallDpiChangeHandler() {
            for (size_t i = 0; i < dpiStates.size(); i++) {
                DpiState* state = dpiStates[i];
                SetWindowLongPtr(state->hwnd, GWLP_WNDPROC, (LONG_PTR)state->prevWndProc);
                delete state;
            }
            dpiStates.clear();
        }

        void setDpiChangeHandlerBypass(bool bypass) {
            dpiBypass = bypass;
        }

        typedef struct { int left, right, top, bottom; } ClayDwmMargins;
        typedef HRESULT (WINAPI *DwmExtendFrameFunc)(HWND, const ClayDwmMargins*);

        // SDL gives a borderless window an empty non-client area, so the
        // window manager draws nothing around it. With its frame extended by
        // one pixel into the client area (under the content, never seen),
        // the window manager considers that the window has a frame again:
        // it draws its shadow and, from Windows 11, rounds its corners and
        // draws its thin border. A maximized or fullscreen window has none.
        bool setWindowBorderlessShadow(SDL_Window* window, bool shadow) {
            HWND hwnd = (HWND)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_WIN32_HWND_POINTER, NULL);
            if (hwnd == NULL) return false;
            HMODULE dwmapi = LoadLibraryW(L"dwmapi.dll");
            if (dwmapi == NULL) return false;
            DwmExtendFrameFunc extendFrame = (DwmExtendFrameFunc)GetProcAddress(dwmapi, "DwmExtendFrameIntoClientArea");
            if (extendFrame == NULL) return false;
            ClayDwmMargins margins = { 0, 0, 0, shadow ? 1 : 0 };
            if (extendFrame(hwnd, &margins) != S_OK) return false;
            // The frame is computed again
            SetWindowPos(hwnd, NULL, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
            return true;
        }

        #else

        bool setWindowBorderlessShadow(SDL_Window* window, bool shadow) {
            return false;
        }


        bool installDpiChangeHandler(SDL_Window* window) {
            return false;
        }

        static void uninstallDpiChangeHandlerOf(SDL_Window* window) {}

        void uninstallDpiChangeHandler() {}

        void setDpiChangeHandlerBypass(bool bypass) {}

        #endif

        // More windows than the main one (desktop). They are all drawn by
        // the GL context of the main window, made current on each in turn.

        #if defined(__APPLE__) && !TARGET_OS_IPHONE
        // Parents to give to windows that were not shown yet (macOS), see
        // createExtraWindow. Only touched on the main thread.
        static std::map<SDL_Window*, SDL_Window*> pendingParents;

        // Called once SDL showed the window. SDL checks that the parent is
        // still a window, so one that was destroyed meanwhile is refused.
        static void applyPendingParent(SDL_Window* window) {
            std::map<SDL_Window*, SDL_Window*>::iterator it = pendingParents.find(window);
            if (it == pendingParents.end()) return;
            SDL_Window* parent = it->second;
            pendingParents.erase(it);
            SDL_SetWindowParent(window, parent);
        }
        #endif

        // Opens a window that is not shown yet (see showWindow). `flags`
        // are the flags every window of the app has; the ones of a tool
        // window are given apart because they do not fit the 32 bits the
        // haxe side keeps its flags in.
        SDL_Window* createExtraWindow(::String title, int x, int y, int width, int height, Uint32 flags, bool utility, bool alwaysOnTop, bool focusable, bool transparent, SDL_Window* parent) {
            SDL_WindowFlags allFlags = (SDL_WindowFlags)flags | SDL_WINDOW_HIDDEN;
            if (utility) allFlags |= SDL_WINDOW_UTILITY;
            if (alwaysOnTop) allFlags |= SDL_WINDOW_ALWAYS_ON_TOP;
            if (!focusable) allFlags |= SDL_WINDOW_NOT_FOCUSABLE;
            if (transparent) allFlags |= SDL_WINDOW_TRANSPARENT;

            SDL_PropertiesID props = SDL_CreateProperties();
            SDL_SetStringProperty(props, SDL_PROP_WINDOW_CREATE_TITLE_STRING, title.utf8_str());
            // Both 0: the place the system gives
            const bool placed = x != 0 || y != 0;
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_X_NUMBER, placed ? x : SDL_WINDOWPOS_UNDEFINED);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_Y_NUMBER, placed ? y : SDL_WINDOWPOS_UNDEFINED);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_WIDTH_NUMBER, width);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_HEIGHT_NUMBER, height);
            SDL_SetNumberProperty(props, SDL_PROP_WINDOW_CREATE_FLAGS_NUMBER, (Sint64)allFlags);
            #if !(defined(__APPLE__) && !TARGET_OS_IPHONE)
            if (parent != NULL) {
                // The window stays above its parent, and is hidden and shown
                // with it
                SDL_SetPointerProperty(props, SDL_PROP_WINDOW_CREATE_PARENT_POINTER, parent);
            }
            #endif

            SDL_Window* window = SDL_CreateWindowWithProperties(props);
            SDL_DestroyProperties(props);

            #if defined(__APPLE__) && !TARGET_OS_IPHONE
            if (window != NULL && parent != NULL) {
                // On macOS a window becomes visible when it is made the child
                // of a visible one, and SDL then takes it as shown, at
                // creation (SDL_PROP_WINDOW_CREATE_PARENT_POINTER) as well as
                // later (SDL_SetWindowParent): the window gets its parent
                // when it is first shown (see showWindow)
                pendingParents[window] = parent;
            }
            #endif

            #if defined(__APPLE__) && !TARGET_OS_IPHONE
            if (window != NULL && utility) {
                // SDL does nothing with the utility flag on macOS
                setWindowUtilityMac(window);
            }
            #endif

            return window;
        }

        // Destroys a window opened with createExtraWindow, after what this
        // file keeps for it was dropped
        void destroyExtraWindow(SDL_Window* window) {
            if (window == NULL) return;
            forgetWindowHitState(window);
            uninstallDpiChangeHandlerOf(window);
            #if defined(__APPLE__) && !TARGET_OS_IPHONE
            forgetWindowTitleBar(window);
            pendingParents.erase(window);
            #endif
            SDL_DestroyWindow(window);
        }

        bool setWindowParent(SDL_Window* window, SDL_Window* parent) {
            return SDL_SetWindowParent(window, parent);
        }

        // Shows a window. `activate` false: it does not take the keyboard
        // from the window that has it (SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN,
        // read by SDL when the window is shown, put back after).
        bool showWindow(SDL_Window* window, bool activate) {
            if (activate) {
                bool shown = SDL_ShowWindow(window);
                #if defined(__APPLE__) && !TARGET_OS_IPHONE
                applyPendingParent(window);
                windowShownMac(window, false);
                #endif
                return shown;
            }
            const char* previous = SDL_GetHint(SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN);
            std::string previousValue = previous != NULL ? previous : "";
            SDL_SetHint(SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN, "0");
            bool result = SDL_ShowWindow(window);
            // Some systems show the window later (X11 maps it when the events
            // are next pumped): done now, while the hint still says no
            SDL_SyncWindow(window);
            if (previous != NULL) {
                SDL_SetHint(SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN, previousValue.c_str());
            }
            else {
                SDL_ResetHint(SDL_HINT_WINDOW_ACTIVATE_WHEN_SHOWN);
            }
            #if defined(__APPLE__) && !TARGET_OS_IPHONE
            // SDL puts a window it does not activate below the key window on
            // macOS: brought above the others, still without the keyboard
            applyPendingParent(window);
            windowShownMac(window, true);
            #endif
            return result;
        }

        bool hideWindow(SDL_Window* window) {
            return SDL_HideWindow(window);
        }

        bool setWindowPosition(SDL_Window* window, int x, int y) {
            return SDL_SetWindowPosition(window, x, y);
        }

        bool setWindowSize(SDL_Window* window, int width, int height) {
            return SDL_SetWindowSize(window, width, height);
        }

        bool setWindowMinimumSize(SDL_Window* window, int width, int height) {
            return SDL_SetWindowMinimumSize(window, width, height);
        }

        bool syncWindow(SDL_Window* window) {
            return SDL_SyncWindow(window);
        }

        // The state of a window as SDL knows it right now, as bits: 1 hidden,
        // 2 minimized, 4 maximized, 8 has the keyboard, 16 fullscreen,
        // 32 occluded
        int windowState(SDL_Window* window) {
            if (window == NULL) return 1;
            const SDL_WindowFlags flags = SDL_GetWindowFlags(window);
            int state = 0;
            if (flags & SDL_WINDOW_HIDDEN) state |= 1;
            if (flags & SDL_WINDOW_MINIMIZED) state |= 2;
            if (flags & SDL_WINDOW_MAXIMIZED) state |= 4;
            if (flags & SDL_WINDOW_INPUT_FOCUS) state |= 8;
            if (flags & SDL_WINDOW_FULLSCREEN) state |= 16;
            if (flags & SDL_WINDOW_OCCLUDED) state |= 32;
            return state;
        }

        // SDL sends SDL_EVENT_QUIT when the last window that is shown asks to
        // close (SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE). With more windows than
        // the main one the app decides what closing a window means, so the
        // hint is turned off while such windows exist, and put back after.
        static bool quitHintOverridden = false;
        static bool quitHintHadValue = false;
        static std::string quitHintValue;

        void setQuitOnLastWindowClose(bool enabled) {
            if (!enabled) {
                if (quitHintOverridden) return;
                const char* previous = SDL_GetHint(SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE);
                quitHintHadValue = previous != NULL;
                quitHintValue = previous != NULL ? previous : "";
                quitHintOverridden = true;
                SDL_SetHint(SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0");
            }
            else {
                if (!quitHintOverridden) return;
                quitHintOverridden = false;
                if (quitHintHadValue) {
                    SDL_SetHint(SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE, quitHintValue.c_str());
                }
                else {
                    SDL_ResetHint(SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE);
                }
            }
        }

        // What the hint said before it was turned off: whether closing the
        // last window quits the app
        bool quitOnLastWindowCloseWanted() {
            if (!quitHintOverridden) {
                return SDL_GetHintBoolean(SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE, true);
            }
            if (!quitHintHadValue) return true;
            return !(quitHintValue == "0" || quitHintValue == "false");
        }

        // Where the pointer is on the desktop, in desktop coordinates
        void getGlobalMouseState(::Array<Float> result) {
            float x = 0, y = 0;
            SDL_GetGlobalMouseState(&x, &y);
            result[0] = x;
            result[1] = y;
        }

        bool captureMouse(bool enabled) {
            return SDL_CaptureMouse(enabled);
        }

        // Appends to `result`, for each display: x, y, width, height of its
        // usable bounds (in desktop coordinates), then its content scale.
        // Returns the number of displays.
        int getDisplays(::Array<Float> result) {
            int count = 0;
            SDL_DisplayID* displays = SDL_GetDisplays(&count);
            if (displays == NULL) {
                return 0;
            }
            int written = 0;
            for (int i = 0; i < count; i++) {
                SDL_Rect rect;
                if (!SDL_GetDisplayUsableBounds(displays[i], &rect) && !SDL_GetDisplayBounds(displays[i], &rect)) {
                    continue;
                }
                float scale = SDL_GetDisplayContentScale(displays[i]);
                if (scale <= 0) scale = 1.0f;
                result->push((Float)rect.x);
                result->push((Float)rect.y);
                result->push((Float)rect.w);
                result->push((Float)rect.h);
                result->push((Float)scale);
                written++;
            }
            SDL_free(displays);
            return written;
        }

        #if defined(SDL_PLATFORM_WINDOWS)
        static int windowIdOfHwnd(HWND hwnd, ::Array<int> candidates) {
            if (hwnd == NULL) return 0;
            for (int i = 0; i < candidates->length; i++) {
                SDL_Window* window = SDL_GetWindowFromID((SDL_WindowID)candidates[i]);
                if (window == NULL) continue;
                HWND candidate = (HWND)SDL_GetPointerProperty(SDL_GetWindowProperties(window), SDL_PROP_WINDOW_WIN32_HWND_POINTER, NULL);
                if (candidate == hwnd) return candidates[i];
            }
            return 0;
        }
        #endif

        // The id of the window, among `candidates` (SDL window ids), that is
        // in front at a point of the desktop (desktop coordinates): 0 when
        // none of them is there, -1 when the system has no way to tell which
        // window is in front (SDL has no such query either). Windows that
        // are not candidates, of this app or of another, are looked through.
        int windowIdAtGlobalPoint(float x, float y, ::Array<int> candidates) {
            if (candidates == null() || candidates->length == 0) {
                return 0;
            }
            #if defined(__APPLE__) && !TARGET_OS_IPHONE
            return windowIdAtGlobalPointMac(x, y, candidates);
            #elif defined(SDL_PLATFORM_WINDOWS)
            POINT point;
            point.x = (LONG)SDL_floorf(x);
            point.y = (LONG)SDL_floorf(y);
            // The window the system itself would give the pointer to
            HWND hit = WindowFromPoint(point);
            if (hit != NULL) {
                int id = windowIdOfHwnd(GetAncestor(hit, GA_ROOT), candidates);
                if (id != 0) return id;
            }
            // It is not a candidate (the image that follows a drag, a window
            // of another app): down the windows of the desktop, front to back
            int guard = 0;
            for (HWND hwnd = GetTopWindow(NULL); hwnd != NULL && guard < 4096; hwnd = GetWindow(hwnd, GW_HWNDNEXT), guard++) {
                if (!IsWindowVisible(hwnd) || IsIconic(hwnd)) continue;
                RECT rect;
                if (!GetWindowRect(hwnd, &rect) || !PtInRect(&rect, point)) continue;
                int id = windowIdOfHwnd(hwnd, candidates);
                if (id != 0) return id;
            }
            return 0;
            #else
            return -1;
            #endif
        }

        bool GL_SetAttribute(int attr, int value) {
            return SDL_GL_SetAttribute((SDL_GLAttr)attr, value);
        }

        SDL_GLContext GL_CreateContext(SDL_Window* window) {
            return SDL_GL_CreateContext(window);
        }

        SDL_GLContext GL_GetCurrentContext() {
            return SDL_GL_GetCurrentContext();
        }

        int GL_GetAttribute(int attr) {
            int value = 0;
            SDL_GL_GetAttribute((SDL_GLAttr)attr, &value);
            return value;
        }

        bool GL_MakeCurrent(SDL_Window* window, SDL_GLContext context) {
            return SDL_GL_MakeCurrent(window, context);
        }

        bool GL_SwapWindow(SDL_Window* window) {
            return SDL_GL_SwapWindow(window);
        }

        bool GL_SetSwapInterval(int interval) {
            return SDL_GL_SetSwapInterval(interval);
        }

        void GL_DestroyContext(SDL_GLContext context) {
            SDL_GL_DestroyContext(context);
        }

        Uint64 getTicks() {
            return SDL_GetTicks();
        }

        void delay(Uint32 ms) {
            SDL_Delay(ms);
        }

        bool pollEvent(SDL_Event* event) {
            return SDL_PollEvent(event);
        }

        // Waits until an event is in the queue (it is left there) or the
        // timeout elapsed. The thread is parked in a GC free zone meanwhile:
        // it can sit here for a whole display period, and a collection asked
        // by another thread must not wait for it. Code called back into haxe
        // while the events are pumped leaves the zone first (the trampolines
        // through hx::SetTopOfStack do it, the menu callbacks of
        // linc_sdl_menu_mac.mm do it explicitly), hence the "try" on the way
        // out: the zone may already have been left.
        bool waitEventTimeout(int timeoutMs) {
            hx::EnterGCFreeZone();
            bool result = SDL_WaitEventTimeout(NULL, timeoutMs);
            hx::TryExitGCFreeZone();
            return result;
        }

        // Wake event: pushed from any thread (`clay.Runner.runInMain`) so that the
        // idle wait of the main loop returns at once. One at most in the queue.
        static Uint32 wakeEventType = 0;
        static SDL_AtomicInt wakeEventQueued;

        void initWakeEvent() {
            if (wakeEventType == 0) {
                wakeEventType = SDL_RegisterEvents(1);
                SDL_SetAtomicInt(&wakeEventQueued, 0);
            }
        }

        bool pushWakeEvent() {
            if (wakeEventType == 0 || wakeEventType == (Uint32)-1) return false;
            if (!SDL_CompareAndSwapAtomicInt(&wakeEventQueued, 0, 1)) return false;
            SDL_Event event;
            SDL_zero(event);
            event.type = wakeEventType;
            event.user.timestamp = SDL_GetTicksNS();
            if (!SDL_PushEvent(&event)) {
                SDL_SetAtomicInt(&wakeEventQueued, 0);
                return false;
            }
            return true;
        }

        bool isWakeEvent(SDL_Event* event) {
            if (wakeEventType == 0 || event->type != wakeEventType) return false;
            SDL_SetAtomicInt(&wakeEventQueued, 0);
            return true;
        }

        void pumpEvents() {
            SDL_PumpEvents();
        }

        int getNumJoysticks() {
            int count = 0;
            SDL_free(SDL_GetJoysticks(&count));
            return count;
        }

        bool isGamepad(SDL_JoystickID instance_id) {
            return SDL_IsGamepad(instance_id);
        }

        SDL_Joystick* openJoystick(SDL_JoystickID instance_id) {
            return SDL_OpenJoystick(instance_id);
        }

        void closeJoystick(SDL_Joystick* joystick) {
            SDL_CloseJoystick(joystick);
        }

        SDL_Gamepad* openGamepad(SDL_JoystickID instance_id) {
            return SDL_OpenGamepad(instance_id);
        }

        void closeGamepad(SDL_Gamepad* gamepad) {
            SDL_CloseGamepad(gamepad);
        }

        const char* getGamepadNameForID(SDL_JoystickID instance_id) {
            return SDL_GetGamepadNameForID(instance_id);
        }

        const char* getJoystickNameForID(SDL_JoystickID instance_id) {
            return SDL_GetJoystickNameForID(instance_id);
        }

        bool gamepadHasRumble(SDL_Gamepad* gamepad) {
            return (bool)SDL_GetNumberProperty(SDL_GetGamepadProperties(gamepad), SDL_PROP_GAMEPAD_CAP_RUMBLE_BOOLEAN, false);
        }

        bool rumbleGamepad(SDL_Gamepad* gamepad, Uint16 low_frequency_rumble, Uint16 high_frequency_rumble, Uint32 duration_ms) {
            return SDL_RumbleGamepad(gamepad, low_frequency_rumble, high_frequency_rumble, duration_ms);
        }

        bool setGamepadSensorEnabled(SDL_Gamepad* gamepad, int type, bool enabled) {
            return SDL_SetGamepadSensorEnabled(gamepad, (SDL_SensorType)type, enabled);
        }

        SDL_JoystickID getJoystickID(SDL_Joystick* joystick) {
            return SDL_GetJoystickID(joystick);
        }
        float getDisplayContentScale(SDL_DisplayID displayID) {
            return SDL_GetDisplayContentScale(displayID);
        }

        void getDisplayUsableBounds(SDL_DisplayID displayID, SDL_Rect* rect) {
            SDL_GetDisplayUsableBounds(displayID, rect);
        }

        // Refresh rate (Hz) of the current mode of the display the window is on,
        // 0 when unknown
        float getWindowRefreshRate(SDL_Window* window) {
            SDL_DisplayID displayID = window != NULL ? SDL_GetDisplayForWindow(window) : 0;
            if (displayID == 0) {
                displayID = SDL_GetPrimaryDisplay();
            }
            if (displayID == 0) {
                return 0.0f;
            }
            const SDL_DisplayMode* mode = SDL_GetCurrentDisplayMode(displayID);
            if (mode == NULL) {
                return 0.0f;
            }
            if (mode->refresh_rate_numerator > 0 && mode->refresh_rate_denominator > 0) {
                return (float)mode->refresh_rate_numerator / (float)mode->refresh_rate_denominator;
            }
            return mode->refresh_rate;
        }

        #if !defined(__APPLE__)
        int setWindowMaxDrawables(SDL_Window* window, int count) {
            return 0;
        }
        #endif

        // Between two animation callbacks the main thread sits in the native
        // run loop, where it never reaches a GC safe point: a collection
        // pause requested meanwhile (e.g. a concurrent GC remark) would have
        // to wait until the thread re-enters haxe code — up to a whole
        // frame. Parking the thread in a GC free zone while it is handed
        // back to the run loop lets collections proceed during that idle
        // time. Trampolines that re-enter haxe code exit the zone first
        // (done automatically by hx::SetTopOfStack) and park again when the
        // outermost trampoline returns; the depth guard keeps a nested
        // trampoline (e.g. an event watch fired while pumping events inside
        // the frame callback) from parking in the middle of haxe code. All
        // of it is thread local so a trampoline running on another thread
        // can never park that thread by mistake.
        static thread_local int _trampolineDepth = 0;
        static thread_local bool _parkInGcFreeZoneAfterTrampoline = false;

        static void _handleTrampolineReturn() {
            if (_trampolineDepth == 0 && _parkInGcFreeZoneAfterTrampoline) {
                hx::EnterGCFreeZone();
            }
        }

        #if (defined(SDL_PLATFORM_IOS) || defined(SDL_PLATFORM_TVOS))
        bool _setiOSAnimationCallback_didBind = false;
        InternaliOSAnimationCallback _setiOSAnimationCallback_callback;

        void _setiOSAnimationCallback_handler(void* userdata) {
            int haxe_stack_ = 99;
            _trampolineDepth++;
            hx::SetTopOfStack(&haxe_stack_, true);
            _setiOSAnimationCallback_callback();
            hx::SetTopOfStack((int *)0, true);
            _trampolineDepth--;
            _parkInGcFreeZoneAfterTrampoline = true;
            _handleTrampolineReturn();
        }

        bool setiOSAnimationCallback(SDL_Window* window, InternaliOSAnimationCallback callback) {
            if (!_setiOSAnimationCallback_didBind) {
                _setiOSAnimationCallback_didBind = true;
                _setiOSAnimationCallback_callback = callback;
                SDL_SetiOSAnimationCallback(window, 1, _setiOSAnimationCallback_handler, NULL);
            }
            else {
                _setiOSAnimationCallback_callback = callback;
            }
            return true;
        }
        #endif

        // Live resize. While the user resizes a window, the system keeps the
        // main thread in its own loop (macOS live resize, Windows modal size
        // loop) and the app's loop gets no tick: SDL then sends
        // SDL_EVENT_WINDOW_EXPOSED with data1 = 1 to the event watchers, from
        // which the app can draw. The callback runs haxe code while SDL pumps
        // the events, possibly inside the GC free zone of waitEventTimeout:
        // the zone is left for the time of the call, like the menu callbacks
        // (the stack top of the main thread is not touched: the haxe frames
        // of the loop are still below).
        static InternalLiveResizeCallback _liveResizeCallback;
        static bool _liveResizeSet = false;
        static bool _liveResizeBound = false;
        static bool _liveResizeRunning = false;

        static bool _liveResizeWatch(void* userdata, SDL_Event* event) {
            if (event->type == SDL_EVENT_WINDOW_EXPOSED && event->window.data1 == 1 && _liveResizeSet && !_liveResizeRunning) {
                _liveResizeRunning = true;
                bool wasFree = hx::TryExitGCFreeZone();
                _liveResizeCallback();
                if (wasFree) hx::EnterGCFreeZone();
                _liveResizeRunning = false;
            }
            return true;
        }

        bool setLiveResizeCallback(SDL_Window* window, InternalLiveResizeCallback callback) {
            _liveResizeCallback = callback;
            _liveResizeSet = true;
            if (!_liveResizeBound) {
                _liveResizeBound = true;
                return SDL_AddEventWatch(_liveResizeWatch, NULL);
            }
            return true;
        }

        bool _setEventWatch_didBind = false;
        static InternalEventWatcherCallback _setEventWatch_eventWatcher;

        static bool _setEventWatch_handler(void* userdata, SDL_Event* event) {
            unsigned int type = event->type;
            if (type != SDL_EVENT_TERMINATING           &&
                type != SDL_EVENT_LOW_MEMORY            &&
                type != SDL_EVENT_WILL_ENTER_BACKGROUND &&
                type != SDL_EVENT_DID_ENTER_BACKGROUND  &&
                type != SDL_EVENT_WILL_ENTER_FOREGROUND &&
                type != SDL_EVENT_DID_ENTER_FOREGROUND
            ) {
                return true;
            }
            else {
                int haxe_stack_ = 99;
                _trampolineDepth++;
                hx::SetTopOfStack(&haxe_stack_, true);
                _setEventWatch_eventWatcher(::cpp::Pointer<SDL_Event>(event));
                hx::SetTopOfStack((int *)0, true);
                _trampolineDepth--;
                _handleTrampolineReturn();
            }
            return true;
        }

        bool setEventWatch(SDL_Window* window, InternalEventWatcherCallback eventWatcher) {
            if (!_setEventWatch_didBind) {
                _setEventWatch_didBind = true;
                _setEventWatch_eventWatcher = eventWatcher;
                SDL_AddEventWatch(_setEventWatch_handler, NULL);
            }
            else {
                _setEventWatch_eventWatcher = eventWatcher;
            }
            return true;
        }

        ::String getBasePath() {
            const char* path = SDL_GetBasePath();
            ::String result = path ? ::String(path) : ::String("");
            return result;
        }

        void startTextInput(SDL_Window* window) {
            SDL_StartTextInput(window);
        }

        void stopTextInput(SDL_Window* window) {
            SDL_StopTextInput(window);
        }

        void setTextInputArea(SDL_Window* window, const SDL_Rect* rect, int cursor) {
            SDL_SetTextInputArea(window, rect, cursor);
        }

        bool getWindowSize(SDL_Window* window, SDLSize* size) {
            int w = 0;
            int h = 0;
            bool result = SDL_GetWindowSize(window, &w, &h);
            size->w = w;
            size->h = h;
            return result;
        }

        bool getWindowSizeInPixels(SDL_Window* window, SDLSize* size) {
            int w = 0;
            int h = 0;
            bool result = SDL_GetWindowSizeInPixels(window, &w, &h);
            size->w = w;
            size->h = h;
            return result;
        }

        SDL_IOStream* ioFromFile(const char* file, const char* mode) {
            return SDL_IOFromFile(file, mode);
        }

        SDL_IOStream* ioFromMem(::Array<unsigned char> mem, size_t size) {
            return SDL_IOFromMem((void*)&mem[0], size);
        }

        size_t ioRead(SDL_IOStream* context, ::Array<unsigned char> dest, size_t size) {
            return SDL_ReadIO(context, (void*)&dest[0], size);
        }

        size_t ioWrite(SDL_IOStream* context, ::Array<unsigned char> src, size_t size) {
            return SDL_WriteIO(context, (const void*)&src[0], size);
        }

        Sint64 ioSeek(SDL_IOStream* context, Sint64 offset, int whence) {
            return SDL_SeekIO(context, offset, (SDL_IOWhence)whence);
        }

        Sint64 ioTell(SDL_IOStream* context) {
            return SDL_TellIO(context);
        }

        bool ioClose(SDL_IOStream* context) {
            return SDL_CloseIO(context);
        }

        // SDL_GetPrefPath() allocates its result: copied into a Haxe string
        // and freed here, like getClipboardText(), otherwise every call
        // (one per storage access) leaks the path
        ::String getPrefPath(const char* org, const char* app) {
            char* path = SDL_GetPrefPath(org, app);
            if (path) {
                ::String result = ::String(path);
                SDL_free(path);
                return result;
            }
            return ::String("");
        }

        bool hasClipboardText() {
            return SDL_HasClipboardText();
        }

        ::String getClipboardText() {
            char* text = SDL_GetClipboardText();
            if (text) {
                ::String result = ::String(text);
                SDL_free(text);
                return result;
            }
            return ::String("");
        }

        bool setClipboardText(const char* text) {
            return SDL_SetClipboardText(text);
        }

        bool openURL(const char* url) {
            return SDL_OpenURL(url);
        }

        ::String getPlatform() {
            return ::String(SDL_GetPlatform());
        }

        bool byteOrderIsBigEndian() {
            return SDL_BYTEORDER == SDL_BIG_ENDIAN;
        }

        SDL_Surface* createRGBSurfaceFrom(::Array<unsigned char> pixels, int width, int height, int depth, int pitch, Uint32 rmask, Uint32 gmask, Uint32 bmask, Uint32 amask) {
            // In SDL3, CreateRGBSurfaceFrom has been replaced with CreateSurfaceFrom
            SDL_PixelFormat format = SDL_GetPixelFormatForMasks(depth, rmask, gmask, bmask, amask);
            return SDL_CreateSurfaceFrom(width, height, format, (void*)&pixels[0], pitch);
        }

        void freeSurface(SDL_Surface* surface) {
            SDL_DestroySurface(surface);
        }
    }
}
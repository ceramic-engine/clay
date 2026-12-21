package clay.sdl;

import clay.Config;
import clay.IdleThrottle;
import clay.Types;
import clay.sdl.SDL;
import cpp.Float32;
import cpp.Int16;
import cpp.Int64;
import cpp.NativeArray;
import cpp.UInt16;
import cpp.UInt32;
import cpp.UInt64;
import haxe.io.Path;
import sys.FileSystem;
import timestamp.Timestamp;

#if clay_use_glew
import glew.GLEW;
#end

#if clay_use_glad
import glad.GLAD;
#end

#if (!clay_no_initial_glclear && linc_opengl)
import opengl.WebGL as GL;
#end

typedef WindowHandle = UInt32;

#if (gles_angle && ios)
@:headerCode('
#include "linc_sdl.h"
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES3/gl3.h>
')
#elseif (clay_dwm_flush && windows)
@:headerCode('
#include "linc_sdl.h"
#ifdef _WIN32
#include <dwmapi.h>
#pragma comment(lib, "dwmapi.lib")
#endif
')
#else
@:headerCode('#include "linc_sdl.h"')
#end
@:access(clay.Clay)
@:access(clay.Input)
@:access(clay.Screen)
class SDLRuntime extends clay.base.BaseRuntime {

/// Properties

    public var gl:SDLGLContext;
    public var window:SDLWindowPointer;
    public var currentSdlEvent:SDLEvent = null;
    public var skipMouseEvents:Bool = false;

    /** Time of the last fractional (precise) wheel event on macOS, see SDL_EVENT_MOUSE_WHEEL */
    var lastPreciseScrollTime:Float = -1.0;
    public var skipKeyboardEvents:Bool = false;
    public var minFrameTime:Float = 0.005;

/// Internal

    static var timestampStart:Float = 0.0;
    /** Window width in pixels */
    var windowW:Int;
    /** Window height in pixels */
    var windowH:Int;
    /** Ratio from SDL window coordinates (mouse, window size) to pixels */
    var pixelDensity:Float = 1.0;
    /** Whether SDL window coordinates are pixels (windows, x11) instead of logical points (mac, ios, wayland) */
    var windowCoordsArePixels:Bool = false;
    var windowFocused:Bool = true;

    #if (ios || tvos || android)
    // A plain field: it is written and read on the main thread only (SDL sends
    // the lifecycle events from there on iOS and on Android). It was a
    // `haxe.atomic.AtomicBool`, which on hxcpp points into an array nothing
    // references: after a collection it read and wrote memory of other objects.
    var mobileInBackground:Bool = false;
    #end

    var gamepads:haxe.ds.IntMap<SDLGamepadPointer>;
    var gamepadInstanceIds:haxe.ds.IntMap<Int> = new haxe.ds.IntMap();
    var joysticks:haxe.ds.IntMap<SDLJoystickPointer>;
    var isSdlFullscreen:Bool = false;
    var fingerIdList:Map<Int64, Int> = new Map();
    var nextFingerId:Int = 1;
    var lastFrameTime:Float = 0;

    var _sdlEvent:SDLEventPointer = null;
    var _sdlPoint:SDLPoint = null;
    var _sdlSize:SDLSize = null;

    #if (gles_angle && ios)
    var _eglDisplay:cpp.RawPointer<Void>;
    var _eglSurface:cpp.RawPointer<Void>;
    var _eglConfig:cpp.RawPointer<Void>;
    #end

    #if (clay_dwm_flush && windows)
    var dwmFlushAvailable:Bool = false;
    #end

    /**
     * True after a frame whose render was skipped (see `Clay.renderSkipped`): nothing was
     * presented, so nothing paces the loop. It then waits for events, one display period
     * at a time, instead of spinning.
     */
    var idle:Bool = false;

    /** While idle: time (`Timestamp.now()`) of the next tick when no discrete event comes before. */
    var idleDeadline:Float = 0;

    /**
     * While idle: the time of the next tick without the throttle (`config.idleUpdateRate`).
     * Activity (an input or window event, a wake from another thread) brings the deadline
     * of a throttled loop back to it.
     */
    var idleBaseDeadline:Float = 0;

    /** Whether the wake event is registered (see `wake()`). */
    static var wakeReady:Bool = false;

    /**
     * Wakes the idle wait of the main loop at once, from any thread (work posted with
     * `Runner.runInMain`). Only while the throttle is on (`config.idleUpdateRate`): without
     * it the loop waits one display period at most, as before.
     */
    public static function wake():Void {

        if (wakeReady && Clay.app != null && (Clay.app.config.idleUpdateRate > 0 || Clay.app.config.hiddenSleepDelay >= 0))
            SDL.pushWakeEvent();

    }

    /** While idle: a discrete event (key, text, button) was polled since the last tick. */
    var idleDiscreteEvent:Bool = false;

    /** Time of the last tick made before its deadline because of a discrete event. */
    var lastEarlyTick:Float = -1;

    /** Period of the display the window is on, in seconds. 0 when unknown. */
    var displayPeriod:Float = 0;

    var displayPeriodDirty:Bool = true;

    #if ((mac || ios || tvos) && gles_angle)
    /** Value of `maximumDrawableCount` last given to the Metal layer (0: none yet) */
    var appliedMaxDrawables:Int = 0;

    /** The Metal layer may have been created again: set its drawable count again */
    var maxDrawablesDirty:Bool = true;
    #end

    #if clay_wait_drawable_first

    /**
     * Margin frame pacing, see `clay.FramePacer`. Its counters (`frames`, `blockedFrames`,
     * `pacedFrames`, `misses`, `pacedMisses`, `period`, `margin`) can be read to see what
     * the loop does.
     */
    public var framePacer(default, null):clay.FramePacer = new clay.FramePacer();

    /**
     * Decides whether the loop waits for its drawable first, see `clay.DrawableWaitGate`
     * (`waitFirst`, `disabled`, `drops`, `resumes`, `backoff`).
     */
    public var drawableWaitGate(default, null):clay.DrawableWaitGate = new clay.DrawableWaitGate();

    /** A frame was presented and no drawable was waited for since */
    var presented:Bool = false;

    /** The current frame waited for its drawable at the start of the loop */
    var waitedDrawableFirst:Bool = false;

    /** The frame presented last had waited for its drawable at the start of the loop */
    var lastFrameWaitedFirst:Bool = false;

    /** Time the work of the current loop iteration started (after the waits) */
    var frameWorkStart:Float = 0;

    var drawableWaitOffLogged:Bool = false;

    #end

/// Lifecycle

    override function init() {

        timestampStart = Timestamp.now();
        name = 'sdl';

        gamepads = new haxe.ds.IntMap();
        joysticks = new haxe.ds.IntMap();

        #if (mac && !ios)
        final debug = Sys.getEnv('CLAY_DEBUG_RESIZE');
        debugResize = debug != null && debug != '' && debug != '0';
        #end

        initSDL();
        initCwd();

        #if android
        cleanupExtractedDirectory();
        #end

    }

    override function ready() {

        createMainWindow();

        #if (clay_dwm_flush && windows)
        initDwmFlush();
        #end

        Log.debug('SDL / ready');

    }

    override function run():Bool {

        var done = true;

        #if (ios || tvos)

        done = false;
        Log.debug('SDL / iOS / attach animation callback');
        SDL.setiOSAnimationCallback(window, iOSAnimationCallback);

        #else

        Log.debug('SDL / running main loop');

        lastFrameTime = Timestamp.now();
        while (!app.shuttingDown) {
            loop(0);
        }

        #end

        return done;

    }

    #if (ios || tvos)
    function iOSAnimationCallback():Void {
        loop(0);
    }
    #end

    override function shutdown(immediate:Bool = false) {

        if (!immediate) {
            SDL.uninstallDpiChangeHandler();
            SDL.quit();
            Log.debug('SDL / shutdown');
        } else {
            Log.debug('SDL / shutdown immediate');
        }

    }

/// Internal

    #if (clay_dwm_flush && windows)

    function initDwmFlush():Void {
        // Check if DWM composition is available and enabled
        var dwmEnabled = untyped __cpp__('
            BOOL enabled = FALSE;
            HRESULT hr = DwmIsCompositionEnabled(&enabled);
            (SUCCEEDED(hr) && enabled)
        ');

        if (dwmEnabled) {
            dwmFlushAvailable = true;
            Log.info('SDL / DWM composition enabled - using DwmFlush() for reliable vsync');
        } else {
            Log.info('SDL / DWM composition disabled - using standard vsync');
        }
    }

    function dwmFlush():Bool {
        if (!dwmFlushAvailable) return false;

        var result = untyped __cpp__('DwmFlush()');
        return result == 0; // S_OK
    }

    #end

    function initSDL() {

        SDL.bind();

        #if (gles_angle && !ios)
        // Set SDL hint to use ANGLE for OpenGL ES
        SDL.setHint(SDL.SDL_HINT_OPENGL_ES_DRIVER, "1");
        #end

        #if mac
        // Keep the momentum of trackpad and Magic Mouse scrolling, like every
        // other macOS app (SDL drops the momentum events by default). SDL
        // reads the hint once, when it starts.
        SDL.setHint(SDL.SDL_HINT_MAC_SCROLL_MOMENTUM, app.config.runtime.scrollMomentum ? "1" : "0");

        // Mouse buttons from the events of AppKit, not from GCMouse (the
        // trackpad of a MacBook is one). With GCMouse, SDL reports every
        // physical click while the app is active, whatever is under the
        // cursor, at the last position the window saw: a click on the menu
        // bar, then the click that closes the menu, became a double click
        // on the title bar. SDL also ignored the clicks other software
        // sends (remote control, accessibility, UI tests). Needs SDL 3.6:
        // an older SDL does not know the hint and keeps using GCMouse.
        SDL.setHint(SDL.SDL_HINT_MAC_USE_GCMOUSE, "0");
        #end

        #if (linux && !android && clay_sdl_prefer_x11)
        // X11 first (through XWayland on a Wayland session), Wayland when
        // there is no X server: an app with several windows needs to know
        // where its windows and the pointer are on the desktop, which
        // Wayland does not tell. The SDL_VIDEO_DRIVER environment variable
        // still wins over this.
        SDL.setHint(SDL.SDL_HINT_VIDEO_DRIVER, "x11,wayland");
        #end

        // Init value pointers
        _sdlEvent = untyped __cpp__('new SDL_Event()');
        _sdlSize = untyped __cpp__('new ::linc::sdl::SDLSize()');
        _sdlPoint = untyped __cpp__('new ::linc::sdl::SDLPoint()');

        // Init SDL
        var status = SDL.init();
        if (!status) {
            throw 'SDL / failed to init: ${SDL.getError()}';
        }

        // Init SDL events subsystem
        if (!SDL.initSubSystem(SDL.SDL_INIT_EVENTS)) {
            throw 'SDL / failed to init events: ${SDL.getError()}';
        } else {
            Log.debug('SDL / init events');
        }

        // Event that wakes the idle wait when work is posted from another thread
        SDL.initWakeEvent();
        wakeReady = true;

        // Init video
        if (!SDL.initSubSystem(SDL.SDL_INIT_VIDEO)) {
            throw 'SDL / failed to init video: ${SDL.getError()}';
        } else {
            Log.debug('SDL / init video');
        }

        #if (soloud_use_sdl || sdl_enable_audio)
        // Init audio
        if (!app.config.audio) {
            Log.debug('SDL / audio disabled by config');
        } else if (!SDL.initSubSystem(SDL.SDL_INIT_AUDIO)) {
            Log.warning('SDL / failed to init audio: ${SDL.getError()}');
        } else {
            Log.debug('SDL / init audio');
        }
        #end

        // Init controllers
        if (!SDL.initSubSystem(SDL.SDL_INIT_GAMEPAD)) {
            Log.warning('SDL / failed to init gamepad: ${SDL.getError()}');
        } else {
            Log.debug('SDL / init gamepad');
        }

        #if clay_sdl_init_sensor
        // Init sensors
        if (!SDL.initSubSystem(SDL.SDL_INIT_SENSOR)) {
            throw 'SDL / failed to init sensor: ${SDL.getError()}';
        } else {
            Log.debug('SDL / init sensor');
        }
        #end

        // Init joystick
        if (!SDL.initSubSystem(SDL.SDL_INIT_JOYSTICK)) {
            Log.warning('SDL / failed to init joystick: ${SDL.getError()}');
        } else {
            Log.debug('SDL / init joystick');
        }

        // Init gamepad
        if (!SDL.initSubSystem(SDL.SDL_INIT_GAMEPAD)) {
            throw 'SDL / failed to init gamepad: ${SDL.getError()}';
        } else {
            Log.debug('SDL / init gamepad');
        }

        #if !clay_sdl_no_haptic
        // Init haptic. Nothing in clay calls the haptic API (gamepad rumble goes through
        // the gamepad API), and on macOS this init alone takes about 160 ms of the launch
        // (it looks for force feedback devices): an app that wants a short launch sets the
        // define `clay_sdl_no_haptic`.
        if (!SDL.initSubSystem(SDL.SDL_INIT_HAPTIC)) {
            Log.warning('SDL / failed to init haptic: ${SDL.getError()}');
        } else {
            Log.debug('SDL / init haptic');
        }
        #end

        // Mobile events
        #if (android || ios || tvos)
        SDL.setEventWatch(window, handleSdlEventWatch);
        #else
        // Frames drawn while the user resizes the window (the system holds the loop)
        SDL.setLiveResizeCallback(window, liveResizeFrame);
        #end

        Log.success('SDL / init success');

    }

    #if ((mac || windows || linux) && !(ios || tvos || android))
    /**
     * The working directory the app was started from, before the runtime
     * changed it to the folder of the app (`initCwd`).
     */
    public static var launchCwd(default, null):String = null;
    #end

    function initCwd() {

        var appPath = app.io.appPath();

        #if ((mac || windows || linux) && !(ios || tvos || android))
        if (launchCwd == null) launchCwd = Sys.getCwd();
        #end

        Log.debug('Runtime / init with app path $appPath');
        if (appPath != null && appPath != '' && appPath.indexOf('://') == -1) {
            // (scheme-style paths like SDL3's android `assets://` are not
            // actual filesystem directories: don't try to cwd into them)
            Sys.setCwd(appPath);
        } else {
            Log.debug('Runtime / no need to change cwd');
        }

    }

    function createMainWindow() {

        Log.debug('SDL / create window');

        var config = app.config;
        var windowConfig = config.window;

        applyGLAttributes(config.render);

        windowW = windowConfig.width;
        windowH = windowConfig.height;

        // Init SDL video subsystem
        if (!SDL.initSubSystem(SDL.SDL_INIT_VIDEO)) {
            throw 'SDL / failed to init video: ${SDL.getError()}';
        } else {
            Log.debug('SDL / init video (window)');
        }

        var videoDriver = SDL.getCurrentVideoDriver();
        windowCoordsArePixels = (videoDriver == 'windows' || videoDriver == 'x11');

        var createWindowWidth:Int = windowConfig.width;
        var createWindowHeight:Int = windowConfig.height;
        if (windowCoordsArePixels #if clay_no_display_scale && videoDriver == 'windows' #end) {
            // Window coordinates are pixels: scale the requested (logical) size
            // with the content scale of the display (DPI settings)
            var contentScale = SDL.getDisplayContentScale(SDL.getPrimaryDisplay());
            createWindowWidth = Math.round(windowConfig.width * contentScale);
            createWindowHeight = Math.round(windowConfig.height * contentScale);
        }

        // Create window
        window = SDL.createWindow(
            windowConfig.title != null ? windowConfig.title : 'clay app',
            windowConfig.x, windowConfig.y,
            createWindowWidth, createWindowHeight,
            windowFlags(windowConfig)
        );

        if (window == null) {
            throw 'SDL / failed to create window: ${SDL.getError()}';
        }

        untyped __cpp__('SDL_SyncWindow({0})', window);

        windowHidden = windowConfig.startsHidden;
        windowMinW = windowConfig.minWidth;
        windowMinH = windowConfig.minHeight;
        if (windowMinW > 0 || windowMinH > 0) {
            applyWindowMinimumSize();
        }

        #if (mac && !ios)
        if (windowConfig.titleBarStyle != 0) {
            SDL.setWindowTitleBarStyle(window, windowConfig.titleBarStyle, windowConfig.titleBarButtonsX, windowConfig.titleBarButtonsY);
        }
        // Phase of the scroll events (gesture, momentum), see SDL_EVENT_MOUSE_WHEEL
        if (!SDL.installScrollPhaseMonitor()) {
            Log.warning('SDL / failed to install the scroll phase monitor');
        }
        #end

        #if !clay_no_display_scale
        if (windowCoordsArePixels && !windowConfig.fullscreen) {
            // The window may have been created on a display with a different
            // scale than the primary display: ensure it matches the requested logical size
            resizeWindowToLogicalSize(windowConfig.width, windowConfig.height);
        }
        // Keep the logical window size when its DPI changes (windows only)
        SDL.installDpiChangeHandler(window);
        #end

        #if windows
        if (windowConfig.borderless && windowConfig.borderlessShadow) {
            SDL.setWindowBorderlessShadow(window, true);
        }
        #end
        applyWindowResizeBorder();

        var windowId:Int = SDL.getWindowID(window);
        mainSdlWindowId = windowId;

        Log.debug('SDL / created window with id: $windowId');
        Log.debug('SDL / creating render context...');

        if (!createRenderContext(window, config.render)) {
            throw 'SDL / failed to create render context: ${SDL.getError()}';
        }

        #if ((mac || ios || tvos) && gles_angle)
        // The EGL surface exists: ANGLE created its Metal layer
        applyMaxDrawables();
        #end

        if (setVSync(config.render.vsync)) {
            Log.info('SDL / vsync ${config.render.vsync ? 'enabled' : 'disabled'}');
        }
        else {
            Log.warning('SDL / failed to ${config.render.vsync ? 'enable' : 'disable'} vsync');
        }

        postRenderContext(window);

        var actualConfig = app.copyWindowConfig(windowConfig);
        var actualRender = app.copyRenderConfig(config.render);

        actualConfig = updateWindowConfig(window, actualConfig);
        actualRender = updateRenderConfig(window, actualRender);

    }

    function applyGLAttributes(render:RenderConfig) {

        Log.debug('SDL / GL / RBGA / ${render.redBits} ${render.greenBits} ${render.blueBits} ${render.alphaBits}');

        SDL.GL_SetAttribute(SDL.SDL_GL_RED_SIZE, render.redBits);
        SDL.GL_SetAttribute(SDL.SDL_GL_GREEN_SIZE, render.greenBits);
        SDL.GL_SetAttribute(SDL.SDL_GL_BLUE_SIZE, render.blueBits);
        SDL.GL_SetAttribute(SDL.SDL_GL_ALPHA_SIZE, render.alphaBits);
        SDL.GL_SetAttribute(SDL.SDL_GL_DOUBLEBUFFER, 1);

        // Set even when 0: SDL's own default depth size is 16, so leaving the
        // attribute alone would still give a depth buffer to a config asking none
        Log.debug('SDL / GL / depth / ${render.depth}');
        SDL.GL_SetAttribute(SDL.SDL_GL_DEPTH_SIZE, render.depth > 0 ? render.depth : 0);

        Log.debug('SDL / GL / stencil / ${render.stencil}');
        SDL.GL_SetAttribute(SDL.SDL_GL_STENCIL_SIZE, render.stencil > 0 ? render.stencil : 0);

        if (render.antialiasing > 0) {
            Log.debug('SDL / GL / MSAA / ${render.antialiasing}');
            SDL.GL_SetAttribute(SDL.SDL_GL_MULTISAMPLEBUFFERS, 1);
            SDL.GL_SetAttribute(SDL.SDL_GL_MULTISAMPLESAMPLES, render.antialiasing);
        }

        var glProfile = switch render.opengl.profile {
            case COMPATIBILITY: SDL.SDL_GL_CONTEXT_PROFILE_COMPATIBILITY;
            case CORE: SDL.SDL_GL_CONTEXT_PROFILE_CORE;
            case GLES: SDL.SDL_GL_CONTEXT_PROFILE_ES;
        }

        Log.debug('SDL / GL / profile / ${render.opengl.profile}');
        SDL.GL_SetAttribute(SDL.SDL_GL_CONTEXT_PROFILE_MASK, glProfile);

        if (render.opengl.profile == CORE) {
            SDL.GL_SetAttribute(SDL.SDL_GL_ACCELERATED_VISUAL, 1);
        } else if (render.opengl.profile == GLES) {
            SDL.GL_SetAttribute(SDL.SDL_GL_ACCELERATED_VISUAL, 1);

            if (render.opengl.major == 0) {
                render.opengl.major = 2;
                render.opengl.minor = 0;
            }
        }

        if (render.opengl.major != 0) {
            Log.debug('SDL / GL / version / ${render.opengl.major}.${render.opengl.minor}');
            SDL.GL_SetAttribute(SDL.SDL_GL_CONTEXT_MAJOR_VERSION, render.opengl.major);
            SDL.GL_SetAttribute(SDL.SDL_GL_CONTEXT_MINOR_VERSION, render.opengl.minor);
        }

    }

    function windowFlags(config:WindowConfig):SDLWindowFlags {

        var flags:SDLWindowFlags = 0;

        #if clay_sdl_headless
        untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_HIDDEN);
        #else
        if (config.startsHidden) untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_HIDDEN);
        #end

        #if (gles_angle && ios)
        untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_METAL);
        #else
        untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_OPENGL);
        #end

        untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_HIGH_PIXEL_DENSITY);

        if (config.resizable)  untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_RESIZABLE);
        if (config.borderless) untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_BORDERLESS);

        if (config.fullscreen) {
            isSdlFullscreen = true;
            if (!config.trueFullscreen) {
                untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_FULLSCREEN);
            } else {
                #if !mac
                untyped __cpp__('{0} |= {1}', flags, SDL.SDL_WINDOW_FULLSCREEN);
                #end
            }
        }

        return flags;

    }

    function createRenderContext(window:SDLWindowPointer, render:RenderConfig):Bool {

        #if (gles_angle && ios)

        // On iOS, when using ANGLE, we need to use EGL API and explicit METAL view
        // THANK YOU: https://gist.github.com/SasLuca/307a523d2c6f2900af5823f0792a8a93

        untyped __cpp__('SDL_MetalView metal_view = SDL_Metal_CreateView({0})', window);
        untyped __cpp__('void* metal_layer = SDL_Metal_GetLayer(metal_view)');

        untyped __cpp__('
        EGLAttrib egl_display_attribs[] = {
            EGL_PLATFORM_ANGLE_TYPE_ANGLE, EGL_PLATFORM_ANGLE_TYPE_METAL_ANGLE,
            EGL_POWER_PREFERENCE_ANGLE, EGL_HIGH_POWER_ANGLE,
            EGL_NONE
        }');

        untyped __cpp__('EGLDisplay egl_display = eglGetPlatformDisplay(EGL_PLATFORM_ANGLE_ANGLE, (void*) EGL_DEFAULT_DISPLAY, egl_display_attribs)');
        if (untyped __cpp__('egl_display == EGL_NO_DISPLAY')) {
            Log.error('SDL / failed to get EGL display');
            return false;
        }

        if (untyped __cpp__('eglInitialize(egl_display, NULL, NULL) == false')) {
            Log.error('SDL / failed to initialize EGL');
            return false;
        }

        untyped __cpp__('
        EGLint egl_config_attribs[] = {
            EGL_RED_SIZE, {0},
            EGL_GREEN_SIZE, {1},
            EGL_BLUE_SIZE, {2},
            EGL_ALPHA_SIZE, {3},
            EGL_DEPTH_SIZE, {4},
            EGL_STENCIL_SIZE, {5},
            EGL_COLOR_BUFFER_TYPE, EGL_RGB_BUFFER,
            EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
            EGL_RENDERABLE_TYPE, EGL_OPENGL_ES3_BIT,
            EGL_SAMPLE_BUFFERS, {6},
            EGL_SAMPLES, {7},
            EGL_NONE
        }',
        render.redBits,
        render.greenBits,
        render.blueBits,
        render.alphaBites,
        render.depth,
        render.stencil,
        render.antialiasing > 0 ? 1 : 0,
        render.antialiasing
        );

        untyped __cpp__('EGLConfig egl_config');
        untyped __cpp__('EGLint egl_configs_count');
        if (untyped __cpp__('!eglChooseConfig(egl_display, egl_config_attribs, &egl_config, 1, &egl_configs_count)')) {
            Log.error('SDL / failed to choose EGL config');
            return false;
        }

        untyped __cpp__('
        EGLint egl_context_attribs[] = {
            EGL_CONTEXT_CLIENT_VERSION, 3,
            EGL_NONE
        }');
        untyped __cpp__('EGLContext egl_context = eglCreateContext(egl_display, egl_config, EGL_NO_CONTEXT, egl_context_attribs)');
        if (untyped __cpp__('egl_context == EGL_NO_CONTEXT')) {
            Log.error('SDL / failed to create EGL contex');
            return false;
        }

        untyped __cpp__('EGLSurface egl_surface = eglCreateWindowSurface(egl_display, egl_config, metal_layer, NULL)');
        if (untyped __cpp__('egl_surface == EGL_NO_SURFACE'))
        {
            Log.error('SDL / failed to create EGL surface');
            return false;
        }

        if (untyped __cpp__('!eglMakeCurrent(egl_display, egl_surface, egl_surface, egl_context)'))
        {
            Log.error('SDL / failed to make EGL context current');
            return false;
        }

        _eglDisplay = untyped __cpp__('egl_display');
        _eglSurface = untyped __cpp__('egl_surface');
        _eglConfig = untyped __cpp__('egl_config');

        var success = true;

        #else

        // Standard SDL GL context creation
        gl = SDL.GL_CreateContext(window);
        var success = (!gl.isNull());

        #end

        if (success) {
            Log.success('SDL / GL init success');
        } else {
            Log.error('SDL / GL init error');
        }

        return success;

    }

    function postRenderContext(window:SDLWindowPointer) {

        if (gl != null) {
            SDL.GL_MakeCurrent(window, gl);
        }

        #if clay_use_glew
        var result = GLEW.init();
        if (result != GLEW.OK) {
            throw 'SDL / failed to setup created render context: ${GLEW.error(result)}';
        } else {
            Log.debug('SDL / GLEW init / ok');
        }
        #end

        // Log OpenGL information
        var vendor = GL.getParameter(GL.VENDOR);
        var renderer = GL.getParameter(GL.RENDERER);
        var version = GL.getParameter(GL.VERSION);

        Log.info('SDL / GL / Vendor: $vendor');
        Log.info('SDL / GL / Renderer: $renderer');
        Log.info('SDL / GL / Version: $version');

        // Also clear the garbage in both front/back buffer
        #if (!clay_no_initial_gl_clear && linc_opengl)

        var color = app.config.render.defaultClear;

        GL.clearDepth(1.0);
        GL.clearStencil(0);
        GL.clearColor(color.r, color.g, color.b, color.a);
        GL.clear(GL.COLOR_BUFFER_BIT | GL.DEPTH_BUFFER_BIT | GL.STENCIL_BUFFER_BIT);
        windowSwap();
        GL.clear(GL.COLOR_BUFFER_BIT | GL.DEPTH_BUFFER_BIT | GL.STENCIL_BUFFER_BIT);

        Clay.app.graphics.setup();

        #end

    }

    function setVSync(enabled:Bool):Bool {
        #if (gles_angle && ios)
        // EGL path
        return untyped __cpp__('eglSwapInterval({0}, {1}) == EGL_TRUE', _eglDisplay, enabled ? 1 : 0);
        #else
        // Standard SDL path (Windows ANGLE D3D11, Linux, etc.)
        return SDL.GL_SetSwapInterval(enabled ? 1 : 0);
        #end
    }

    function updateWindowConfig(window:SDLWindowPointer, config:WindowConfig):WindowConfig {

        if (config.fullscreen) {
            if (config.trueFullscreen) {
                #if mac
                SDL.setWindowFullscreen(window, true);
                #end
            }
        }

        updateWindowMetrics();
        SDL.getWindowPosition(window, _sdlPoint);
        config.x = _sdlPoint.x;
        config.y = _sdlPoint.y;
        windowPosX = _sdlPoint.x;
        windowPosY = _sdlPoint.y;

        var scale = windowDevicePixelRatio();
        config.width = Math.round(windowW / scale);
        config.height = Math.round(windowH / scale);

        Log.debug('SDL / window / x=${config.x} y=${config.y} w=${config.width} h=${config.height} pixels=${windowW}x${windowH} scale=$scale pixelDensity=$pixelDensity');

        return config;

    }

    /** Update window size in pixels and pixel density from the current SDL window state */
    function updateWindowMetrics():Void {

        SDL.getWindowSizeInPixels(window, _sdlSize);
        windowW = _sdlSize.w;
        windowH = _sdlSize.h;

        #if android
        // Unchanged android behavior (pointer coordinates use the computed density)
        pixelDensity = windowDevicePixelRatio();
        #else
        pixelDensity = SDL.getWindowPixelDensity(window);
        if (pixelDensity <= 0) {
            pixelDensity = 1.0;
        }
        #end

    }

    /**
     * Resize the window so that its size matches the given logical size with the current display scale.
     * Returns `false` if the window already had the requested size.
     */
    function resizeWindowToLogicalSize(width:Int, height:Int):Bool {

        var scale = windowDevicePixelRatio();
        var density = SDL.getWindowPixelDensity(window);
        if (density <= 0) {
            density = 1.0;
        }
        var targetWidth = Math.round(width * scale / density);
        var targetHeight = Math.round(height * scale / density);

        SDL.getWindowSize(window, _sdlSize);
        if (_sdlSize.w != targetWidth || _sdlSize.h != targetHeight) {
            Log.debug('SDL / resize window from ${_sdlSize.w}x${_sdlSize.h} to ${targetWidth}x${targetHeight} (scale=$scale)');
            SDL.setDpiChangeHandlerBypass(true);
            untyped __cpp__('SDL_SetWindowSize({0}, {1}, {2})', window, targetWidth, targetHeight);
            untyped __cpp__('SDL_SyncWindow({0})', window);
            SDL.setDpiChangeHandlerBypass(false);
            return true;
        }

        return false;

    }

    function updateRenderConfig(window:SDLWindowPointer, render:RenderConfig):RenderConfig {

        #if (gles_angle && ios)

        untyped __cpp__('
        EGLDisplay egl_display = {0};
        EGLConfig egl_config = {1};

        EGLint actual_red_size, actual_green_size, actual_blue_size, actual_alpha_size;
        EGLint actual_depth_size, actual_stencil_size;
        EGLint actual_surface_type, actual_renderable_type;
        EGLint actual_sample_buffers, actual_samples;

        eglGetConfigAttrib(egl_display, egl_config, EGL_RED_SIZE, &actual_red_size);
        eglGetConfigAttrib(egl_display, egl_config, EGL_GREEN_SIZE, &actual_green_size);
        eglGetConfigAttrib(egl_display, egl_config, EGL_BLUE_SIZE, &actual_blue_size);
        eglGetConfigAttrib(egl_display, egl_config, EGL_ALPHA_SIZE, &actual_alpha_size);
        eglGetConfigAttrib(egl_display, egl_config, EGL_DEPTH_SIZE, &actual_depth_size);
        eglGetConfigAttrib(egl_display, egl_config, EGL_STENCIL_SIZE, &actual_stencil_size);
        eglGetConfigAttrib(egl_display, egl_config, EGL_SURFACE_TYPE, &actual_surface_type);
        eglGetConfigAttrib(egl_display, egl_config, EGL_RENDERABLE_TYPE, &actual_renderable_type);
        eglGetConfigAttrib(egl_display, egl_config, EGL_SAMPLE_BUFFERS, &actual_sample_buffers);
        eglGetConfigAttrib(egl_display, egl_config, EGL_SAMPLES, &actual_samples);
        ',
        _eglDisplay, _eglConfig);

        render.antialiasing = untyped __cpp__('actual_samples');
        render.redBits      = untyped __cpp__('actual_red_size');
        render.greenBits    = untyped __cpp__('actual_green_size');
        render.blueBits     = untyped __cpp__('actual_blue_size');
        render.alphaBits    = untyped __cpp__('actual_alpha_size');
        render.depth        = untyped __cpp__('actual_depth_size');
        render.stencil      = untyped __cpp__('actual_stencil_size');

        render.opengl.major = 3;
        render.opengl.minor = 0;
        render.opengl.profile = GLES;

        #else

        render.antialiasing = SDL.GL_GetAttribute(SDL.SDL_GL_MULTISAMPLESAMPLES);
        render.redBits      = SDL.GL_GetAttribute(SDL.SDL_GL_RED_SIZE);
        render.greenBits    = SDL.GL_GetAttribute(SDL.SDL_GL_GREEN_SIZE);
        render.blueBits     = SDL.GL_GetAttribute(SDL.SDL_GL_BLUE_SIZE);
        render.alphaBits    = SDL.GL_GetAttribute(SDL.SDL_GL_ALPHA_SIZE);
        render.depth        = SDL.GL_GetAttribute(SDL.SDL_GL_DEPTH_SIZE);
        render.stencil      = SDL.GL_GetAttribute(SDL.SDL_GL_STENCIL_SIZE);

        render.opengl.major = SDL.GL_GetAttribute(SDL.SDL_GL_CONTEXT_MAJOR_VERSION);
        render.opengl.minor = SDL.GL_GetAttribute(SDL.SDL_GL_CONTEXT_MINOR_VERSION);

        var profile:Int = SDL.GL_GetAttribute(SDL.SDL_GL_CONTEXT_PROFILE_MASK);
        switch profile {

            case SDL.SDL_GL_CONTEXT_PROFILE_COMPATIBILITY:
               render.opengl.profile = COMPATIBILITY;

            case SDL.SDL_GL_CONTEXT_PROFILE_CORE:
               render.opengl.profile = CORE;

            case SDL.SDL_GL_CONTEXT_PROFILE_ES:
               render.opengl.profile = GLES;

        }

        #end

        return render;

    }

    #if android

    function cleanupExtractedDirectory() {

        var extractedPathDir = Path.join([app.io.appPathPrefs(), 'clay', 'extracted']);
        if (FileSystem.exists(extractedPathDir)) {
            Log.debug('Android / cleanup extracted directory');
            Files.deleteRecursive(extractedPathDir);
        }

    }

    #end

/// Public API

    #if android

    var _didFetchAndroidDPI:Bool = false;
    var _computedAndroidDensity:Float = 1.0;

    #end

    override function windowDevicePixelRatio():Float {

        #if android

        if (!_didFetchAndroidDPI) {
            _didFetchAndroidDPI = true;

            untyped __cpp__('SDL_DisplayID display = SDL_GetPrimaryDisplay()');
            final scale:Float = untyped __cpp__('(::Float)SDL_GetDisplayContentScale(display)');
            var density = Math.round(scale);
            if (density < 1) {
                density = 1;
            }
            _computedAndroidDensity = density;
        }

        return _computedAndroidDensity;

        #else

        if (window == null) {
            return 1.0;
        }

        #if clay_no_display_scale
        // Legacy behavior: ignore the display scale (DPI settings) on platforms
        // where window coordinates are pixels (windows, x11)
        var scale:Float = SDL.getWindowPixelDensity(window);
        #else
        // Pixel density multiplied by the content scale of the display:
        // works for platforms using logical points (mac, ios, wayland)
        // as well as platforms using pixels (windows, x11)
        var scale:Float = SDL.getWindowDisplayScale(window);
        #end

        return scale > 0 ? scale : 1.0;

        #end

    }

    /**
     * Ratio from SDL window coordinates to pixels
     * (2 on mac retina displays, 1 on windows as window coordinates are already pixels)
     */
    public function windowPixelDensity():Float {

        return pixelDensity;

    }

    override inline public function windowWidth():Int {

        return windowW;

    }

    override inline public function windowHeight():Int {

        return windowH;

    }

    public function setWindowTitle(title:String):Void {

        app.config.window.title = title;
        SDL.setWindowTitle(window, title);

    }

    public function minimizeWindow():Void {

        SDL.minimizeWindow(window);

    }

    public function maximizeWindow():Void {

        SDL.maximizeWindow(window);

    }

    public function restoreWindow():Void {

        SDL.restoreWindow(window);

    }

    var windowPosX:Int = 0;

    var windowPosY:Int = 0;

    /**
     * Horizontal position of the window (its content area) in the desktop
     * coordinates of the system (`SDL_GetWindowPosition`: points on macOS
     * and Wayland, pixels on Windows and X11), updated when the window moves.
     */
    public function windowPositionX():Int {

        return windowPosX;

    }

    /** Vertical position of the window, see `windowPositionX`. */
    public function windowPositionY():Int {

        return windowPosY;

    }

    /**
     * Moves the window to the given position, in desktop coordinates (see
     * `windowPositionX`). A `MOVED` window event follows when the position changes.
     * Returns `false` when the window cannot be moved (mobile, fullscreen,
     * refused by the system).
     */
    public function setWindowPosition(x:Int, y:Int):Bool {

        #if (ios || tvos || android)

        return false;

        #else

        if (window == null || app.config.window.fullscreen) {
            return false;
        }

        final result:Bool = untyped __cpp__('SDL_SetWindowPosition({0}, {1}, {2})', window, x, y);
        if (result) {
            untyped __cpp__('SDL_SyncWindow({0})', window);
            SDL.getWindowPosition(window, _sdlPoint);
            windowPosX = _sdlPoint.x;
            windowPosY = _sdlPoint.y;
        }
        return result;

        #end

    }

    /**
     * Writes into `result` the usable bounds (`x, y, width, height`, without
     * the menu bar, the dock or the task bar) of the display the window is
     * on, in desktop coordinates (see `windowPositionX`). Returns `false` when the
     * system does not tell.
     */
    public function windowDisplayUsableBounds(result:Array<Int>):Bool {

        if (window == null) {
            return false;
        }

        while (result.length < 4) result.push(0);
        return SDL.getWindowDisplayUsableBounds(window, result);

    }

    /**
     * Number of desktop coordinate units (see `windowPositionX`) per logical unit of
     * the window size: 1 where the system counts in points (macOS, Wayland),
     * the display scale where it counts in pixels (Windows, X11).
     */
    public function windowDesktopScale():Float {

        #if clay_no_display_scale
        return 1.0;
        #else
        return windowCoordsArePixels ? windowDevicePixelRatio() : 1.0;
        #end

    }

    var windowMinW:Int = 0;

    var windowMinH:Int = 0;

    /**
     * Sets the smallest size the user can give to the window, in logical
     * units (same unit as the `width` and `height` of the window config);
     * 0 removes the minimum on that axis.
     */
    public function setWindowMinimumSize(width:Int, height:Int):Void {

        windowMinW = width > 0 ? width : 0;
        windowMinH = height > 0 ? height : 0;
        app.config.window.minWidth = windowMinW;
        app.config.window.minHeight = windowMinH;
        applyWindowMinimumSize();

    }

    function applyWindowMinimumSize():Void {

        #if !(ios || tvos || android)
        if (window == null) return;
        // Logical units to window coordinates, like `resizeWindowToLogicalSize`
        var scale = windowDevicePixelRatio();
        var density = SDL.getWindowPixelDensity(window);
        if (density <= 0) {
            density = 1.0;
        }
        final minW:Int = Math.round(windowMinW * scale / density);
        final minH:Int = Math.round(windowMinH * scale / density);
        untyped __cpp__('SDL_SetWindowMinimumSize({0}, {1}, {2})', window, minW, minH);
        #end

    }

    /** Whether the window was created hidden (`config.window.startsHidden`) and is not shown yet. */
    var windowHidden:Bool = false;

    var showWindowAfterFrame:Bool = false;

    #if (mac && !ios)
    /**
     * `CLAY_DEBUG_RESIZE` set: every window event, and each frame of the
     * 1.5 seconds after one, is printed with the sizes of the window, of its
     * pixels and of the Metal layer, to tell why a frame shows a former size.
     */
    var debugResize:Bool = false;

    /** Frames are printed until this time (`Timestamp.now()`). */
    var debugResizeUntil:Float = -1;

    function debugResizeLog(what:String):Void {
        SDL.getWindowSize(window, _sdlSize);
        final points = _sdlSize.w + 'x' + _sdlSize.h;
        SDL.getWindowSizeInPixels(window, _sdlSize);
        final pixels = _sdlSize.w + 'x' + _sdlSize.h;
        Sys.println('resize t=' + (Math.round((Timestamp.now() - timestampStart) * 10000) / 10) + ' ' + what
            + ' window=' + points + ' pixels=' + pixels + ' metrics=' + windowW + 'x' + windowH + '@' + pixelDensity
            + ' ' + SDL.windowLayerDescribe(window));
    }

    static function windowEventName(type:Int):String {
        return switch type {
            case 0x202: 'SHOWN';
            case 0x203: 'HIDDEN';
            case 0x204: 'EXPOSED';
            case 0x205: 'MOVED';
            case 0x206: 'RESIZED';
            case 0x207: 'PIXEL_SIZE_CHANGED';
            case 0x208: 'METAL_VIEW_RESIZED';
            case 0x209: 'MINIMIZED';
            case 0x20A: 'MAXIMIZED';
            case 0x20B: 'RESTORED';
            case 0x20E: 'FOCUS_GAINED';
            case 0x20F: 'FOCUS_LOST';
            case 0x213: 'DISPLAY_CHANGED';
            case 0x214: 'DISPLAY_SCALE_CHANGED';
            case 0x216: 'OCCLUDED';
            case 0x217: 'ENTER_FULLSCREEN';
            case 0x218: 'LEAVE_FULLSCREEN';
            case _: 'event 0x' + StringTools.hex(type);
        }
    }
    #end

    /**
     * Shows a window created hidden (`config.window.startsHidden`) right
     * after the next frame is presented, so that its first visible content
     * is a drawn frame. Does nothing if the window is already shown. Hidden
     * test windows (`clay_sdl_headless`) are never shown.
     */
    public function showWindowAfterNextFrame():Void {

        if (windowHidden) {
            showWindowAfterFrame = true;
        }

    }

    /**
     * Shows now a window created hidden (`config.window.startsHidden`).
     * Hidden test windows (`clay_sdl_headless`) are never shown.
     */
    public function showWindow():Void {

        showWindowAfterFrame = false;
        if (!windowHidden) return;
        windowHidden = false;
        #if !clay_sdl_headless
        if (window != null) {
            untyped __cpp__('SDL_ShowWindow({0})', window);
            #if (mac && !ios)
            // Showing does not activate the app: since macOS 14 nothing else
            // brings an app whose window was hidden at launch to the front
            // (SDL no longer activates it), so its window stayed behind
            // until the dock icon was clicked. Raising activates the app.
            SDL.raiseWindow(window);
            #end
        }
        #end

    }

    /**
     * Title bar of the window on macOS; does nothing elsewhere. `style`: 0
     * the title bar of the system, 1 overlay (the content takes the whole
     * window, the title bar is transparent and the title hidden). With the
     * overlay style, `buttonsX` and `buttonsY` are the distances from the
     * left and top edges of the window to the left of the close button and
     * to the top of the window buttons, in points (negative: the place the
     * system gives). The position is kept through resizes and fullscreen.
     */
    public function setWindowTitleBarStyle(style:Int, buttonsX:Float, buttonsY:Float):Void {

        app.config.window.titleBarStyle = style;
        app.config.window.titleBarButtonsX = buttonsX;
        app.config.window.titleBarButtonsY = buttonsY;
        #if (mac && !ios)
        if (window != null) {
            SDL.setWindowTitleBarStyle(window, style, buttonsX, buttonsY);
        }
        #end

    }

    /**
     * Diagnostics: whether the system reports the window as visible right
     * now (macOS `occlusionState`): 1 visible, 0 not visible, -1 unknown
     * (other platforms). The loop itself follows the window events.
     */
    public function windowOcclusionVisible():Int {

        #if (mac && !ios)
        return window != null ? SDL.windowOcclusionVisible(window) : -1;
        #else
        return -1;
        #end

    }

    /**
     * Test support: the state of the title bar read back from the system
     * (macOS, see `SDL.windowTitleBarDescribe`), an empty string elsewhere.
     */
    public function windowTitleBarDescribe():String {

        #if (mac && !ios)
        return window != null ? SDL.windowTitleBarDescribe(window) : '';
        #else
        return '';
        #end

    }

    /**
     * Test support: whether a press at (`x`, `y`) may move the window
     * (macOS, see `SDL.windowTitleBarCanMoveAt`), an empty string elsewhere.
     */
    public function windowTitleBarCanMoveAt(x:Int, y:Int):String {

        #if (mac && !ios)
        return window != null ? SDL.windowTitleBarCanMoveAt(window, x, y) : '';
        #else
        return '';
        #end

    }

    /**
     * Preferred locales of the user as BCP 47 tags, most wanted first
     * (`SDL_GetPreferredLocales`), empty when the system does not tell.
     */
    public function preferredLocales():Array<String> {

        return SDL.getPreferredLocales();

    }

    public function isWindowMaximized():Bool {

        return SDL.isWindowMaximized(window);

    }

    /**
     * Resizes the window to the given logical size (same unit as the `width`
     * and `height` of the window config).
     * Returns `true` if the size of the window did change, `false` if the request
     * had no effect (mobile, fullscreen, same size, or refused by the system).
     */
    public function setWindowSize(width:Int, height:Int):Bool {

        #if (ios || tvos || android)

        return false;

        #else

        if (window == null || width <= 0 || height <= 0) {
            return false;
        }

        if (app.config.window.fullscreen) {
            // A fullscreen window cannot be resized
            return false;
        }

        SDL.getWindowSizeInPixels(window, _sdlSize);
        var prevW:Int = _sdlSize.w;
        var prevH:Int = _sdlSize.h;

        if (SDL.isWindowMaximized(window)) {
            // A maximized window ignores size requests: restore it first
            SDL.restoreWindow(window);
            untyped __cpp__('SDL_SyncWindow({0})', window);
        }

        resizeWindowToLogicalSize(width, height);

        SDL.getWindowSizeInPixels(window, _sdlSize);
        return _sdlSize.w != prevW || _sdlSize.h != prevH;

        #end

    }

    /**
     * Opens the system menu of the window at the given position, in logical
     * units of the window (the unit of its config's `width` and `height`),
     * where the platform has one: Windows, some Linux desktops.
     */
    public function showWindowMenu(x:Float, y:Float):Void {

        final scale = windowDesktopScale();
        SDL.showWindowSystemMenu(window, Std.int(x * scale), Std.int(y * scale));

    }

    /** Thickness of the edges that resize a borderless resizable window, in logical units. */
    static inline final RESIZE_BORDER:Float = 5;

    /**
     * A borderless window has no border of the system left to resize it
     * from (Windows, Linux): while the window is borderless and resizable,
     * its edges resize it, like the border did. macOS keeps resizing a
     * borderless window by itself.
     */
    function applyWindowResizeBorder():Void {

        #if (windows || linux)
        final config = app.config.window;
        SDL.setWindowResizeBorder(window, config.borderless && config.resizable ? RESIZE_BORDER * windowDesktopScale() : 0);
        #end

    }

    /** The hit regions as they were given (logical units), kept for a change of display scale. */
    var windowHitRegions:Array<Float> = [];

    /**
     * Sets the regions of the window that move or resize it when dragged:
     * a flat list of `x, y, width, height, kind` in logical units of the
     * window (the unit of its config's `width` and `height`; kind: 0 normal,
     * 1 draggable, 2 to 9 resize from the top left corner clockwise to the
     * left edge), the last matching region wins.
     */
    public function setWindowHitRegions(regions:Array<Float>):Void {

        windowHitRegions = regions != null ? regions.copy() : [];
        applyWindowHitRegions();

    }

    /**
     * Gives SDL the hit regions in its window coordinates: points on macOS
     * and Wayland, pixels on Windows and X11, where the logical units are
     * multiplied by the display scale.
     */
    function applyWindowHitRegions():Void {

        final scale = windowDesktopScale();
        if (scale == 1.0) {
            SDL.setWindowHitRegions(window, windowHitRegions);
            return;
        }
        final scaled:Array<Float> = [];
        var i = 0;
        while (i + 4 < windowHitRegions.length) {
            scaled.push(windowHitRegions[i] * scale);
            scaled.push(windowHitRegions[i + 1] * scale);
            scaled.push(windowHitRegions[i + 2] * scale);
            scaled.push(windowHitRegions[i + 3] * scale);
            scaled.push(windowHitRegions[i + 4]);
            i += 5;
        }
        SDL.setWindowHitRegions(window, scaled);

    }

    /**
     * Brings the window to the front and gives it the keyboard focus
     * (`SDL_RaiseWindow`; on macOS this activates the app). SDL does nothing
     * for a hidden or minimized window, and hidden test windows
     * (`clay_sdl_headless`) are never raised.
     */
    public function activateWindow():Void {

        #if !clay_sdl_headless
        SDL.raiseWindow(window);
        #end

    }

    /** Whether the window has the keyboard focus (SDL focus events). */
    public function isWindowFocused():Bool {

        return windowFocused;

    }

    var systemThemeDark:Bool = false;

    var systemThemeRead:Bool = false;

    /**
     * Whether the system uses a dark theme (`SDL_GetSystemTheme`; light when
     * the system does not tell). `events.systemThemeChange` is called when
     * SDL reports a change.
     */
    public function isSystemThemeDark():Bool {

        if (!systemThemeRead) {
            systemThemeRead = true;
            systemThemeDark = SDL.getSystemTheme() == SDL.SYSTEM_THEME_DARK;
        }
        return systemThemeDark;

    }

    function handleSystemThemeChange():Void {

        final dark = SDL.getSystemTheme() == SDL.SYSTEM_THEME_DARK;
        if (!systemThemeRead || dark != systemThemeDark) {
            systemThemeRead = true;
            systemThemeDark = dark;
            app.events.systemThemeChange(dark);
        }

    }

    #if (mac && !ios)
    var autoHideScrollbarsValue:Bool = false;

    var autoHideScrollbarsRead:Bool = false;

    var autoHideScrollbarsChanges:Int = 0;
    #elseif windows
    var autoHideScrollbarsValue:Bool = false;

    var autoHideScrollbarsRead:Bool = false;
    #end

    /**
     * Whether the user prefers scrollbars that only show while scrolling.
     *
     * macOS: the preferred scroller style is overlay (System Settings,
     * Appearance, "Show scroll bars"), and `events.autoHideScrollbarsChange`
     * is called when it changes. Windows: `UISettings.AutoHideScrollBars`
     * (Settings, Accessibility, Visual effects, "Always show scrollbars"
     * off), else the registry value `DynamicScrollbars`, else false; read
     * once, like GPUI (untested: written without a Windows machine). iOS,
     * tvOS and Android: true (scroll indicators only show while
     * scrolling). Linux: false.
     */
    public function autoHideScrollbars():Bool {

        #if (mac && !ios)
        if (!autoHideScrollbarsRead) {
            autoHideScrollbarsRead = true;
            autoHideScrollbarsValue = SDL.autoHideScrollbars();
            autoHideScrollbarsChanges = SDL.autoHideScrollbarsChangeCount();
        }
        return autoHideScrollbarsValue;
        #elseif windows
        if (!autoHideScrollbarsRead) {
            autoHideScrollbarsRead = true;
            autoHideScrollbarsValue = SDL.autoHideScrollbars();
        }
        return autoHideScrollbarsValue;
        #elseif (ios || tvos || android)
        return true;
        #else
        return false;
        #end

    }

    #if (mac && !ios)
    /** Reads the scroller style again after the system said it changed. */
    function pollAutoHideScrollbars():Void {

        final changes = SDL.autoHideScrollbarsChangeCount();
        if (changes != autoHideScrollbarsChanges) {
            autoHideScrollbarsChanges = changes;
            final autoHide = SDL.autoHideScrollbars();
            if (autoHide != autoHideScrollbarsValue) {
                autoHideScrollbarsValue = autoHide;
                app.events.autoHideScrollbarsChange(autoHide);
            }
        }

    }
    #end

    #if (mac && !ios)
    var menuBarInstalled:Bool = false;

    /** An error thrown by a menu callback, rethrown once back in the main loop. */
    var menuCallbackError:Dynamic = null;
    var hasMenuCallbackError:Bool = false;
    #end

    /**
     * Installs the application menu bar (see `clay.MenuItemSpec`).
     *
     * macOS: an `NSMenu` set as the main menu, replacing SDL's default menus.
     * Chosen items call `events.menuAction(id)`, opening menus
     * `events.menuWillOpen()`, and the system asks `events.menuItemEnabled(id)`
     * to validate items. A shortcut is first delivered as a key down
     * (`events.keyDown`), immediately followed by `events.menuKeyEquivalent(id)`:
     * the menu itself does not run the item, the app does if it did not
     * handle the key (the order of a native window, then the menu).
     *
     * Windows and Linux: does nothing (no application menu bar; a menu per
     * window would be needed).
     */
    public function setMenuBar(menus:Array<clay.MenuItemSpec>):Void {

        #if (mac && !ios)
        installMenuCallbacks();
        menuBarInstalled = true;
        SDL.menuBarBegin();
        if (menus != null) {
            for (menu in menus) {
                addMenuBarItem(0, menu);
            }
        }
        SDL.menuBarCommit();
        #end

    }

    /**
     * Installs the menu shown when the app icon in the dock is right
     * clicked (see `clay.MenuItemSpec`), replacing the current one; an empty
     * list removes it.
     *
     * macOS: an `NSMenu` given by the application delegate
     * (`applicationDockMenu:`). Its items call `events.menuAction(id)` and are
     * validated with `events.menuItemEnabled(id)`, like the menu bar items
     * (their ids must not collide). Elsewhere: does nothing.
     */
    public function setDockMenu(items:Array<clay.MenuItemSpec>):Void {

        #if (mac && !ios)
        installMenuCallbacks();
        SDL.dockMenuBegin();
        if (items != null) {
            for (item in items) {
                addDockMenuItem(0, item);
            }
        }
        SDL.dockMenuCommit();
        #end

    }

    #if (mac && !ios)
    var menuCallbacksInstalled:Bool = false;

    function installMenuCallbacks():Void {

        if (!menuCallbacksInstalled) {
            menuCallbacksInstalled = true;
            SDL.setMenuCallbacks(handleMenuValidate, handleMenuAction, handleMenuWillOpen);
        }

    }

    function addDockMenuItem(parent:Int, item:clay.MenuItemSpec):Void {

        final handle = SDL.dockMenuAddItem(
            parent, item.kind, item.title != null ? item.title : '', item.key != null ? item.key : '',
            item.modifiers, item.role, item.id, item.enabled, item.checked
        );
        if (handle > 0 && item.items != null) {
            for (child in item.items) {
                addDockMenuItem(handle, child);
            }
        }

    }

    function addMenuBarItem(parent:Int, item:clay.MenuItemSpec):Void {

        final handle = SDL.menuBarAddItem(
            parent, item.kind, item.title != null ? item.title : '', item.key != null ? item.key : '',
            item.modifiers, item.role, item.id, item.enabled, item.checked
        );
        if (handle > 0 && item.items != null) {
            for (child in item.items) {
                addMenuBarItem(handle, child);
            }
        }

    }

    // The menu callbacks run inside SDL's event pump, under AppKit frames:
    // errors are kept and rethrown once back in the main loop

    function handleMenuValidate(id:Int):Bool {

        try {
            return app.events.menuItemEnabled(id);
        } catch (e:Dynamic) {
            keepMenuCallbackError(e);
            return false;
        }

    }

    function handleMenuAction(id:Int):Void {

        try {
            app.events.menuAction(id);
        } catch (e:Dynamic) {
            keepMenuCallbackError(e);
        }

    }

    function handleMenuWillOpen():Void {

        try {
            app.events.menuWillOpen();
        } catch (e:Dynamic) {
            keepMenuCallbackError(e);
        }

    }

    function keepMenuCallbackError(e:Dynamic):Void {

        if (!hasMenuCallbackError) {
            hasMenuCallbackError = true;
            menuCallbackError = e;
        }

    }

    function rethrowMenuCallbackError():Void {

        if (hasMenuCallbackError) {
            final e = menuCallbackError;
            hasMenuCallbackError = false;
            menuCallbackError = null;
            throw e;
        }

    }
    #end

    #if ((mac || windows || linux) && !(ios || tvos || android))

    /** The files of the drop being received (between `SDL_EVENT_DROP_BEGIN` and `SDL_EVENT_DROP_COMPLETE`). */
    var droppedFiles:Array<String> = null;

    /** The window files are dragged over (0: none), told to the app with `events.filesDragEnter` at their first position. */
    var dragOverWindowId:Int = 0;

    /** The files handed to the app with no window by the events read so far (see `flushAppDroppedFiles`). */
    var appDroppedFiles:Array<String> = null;

    /**
     * Files dropped on a window, or handed to the app by the system (on
     * macOS, SDL makes the same events of a file opened with the app from
     * the Finder, dropped on its Dock icon or given with `open -a`, with no
     * window then): SDL sends one event for each file, then one that ends
     * the drop, which is when `events.filesDropped` gets them all. The
     * system hands several files over one by one, each as a drop of its
     * own: those are told together once the events at hand were read.
     *
     * While files are dragged over a window, SDL tells their position
     * (`SDL_EVENT_DROP_POSITION`, after a `SDL_EVENT_DROP_BEGIN`): the
     * first one is `events.filesDragEnter`, the next ones
     * `events.filesDragMove`. A drop with files is told with its position
     * (`events.filesDroppedAt`, then `events.filesDropped`); an end without
     * files means they left the window (`events.filesDragLeave`).
     */
    function handleDropEvent(e:SDLEvent):Void {

        final type:Int = e.type;
        if (type == SDL.SDL_EVENT_DROP_BEGIN) {
            droppedFiles = [];
        }
        else if (type == SDL.SDL_EVENT_DROP_POSITION) {
            final windowId:Int = Std.int(e.dropWindowID);
            if (windowId != 0) {
                final x = eventToPixels(e, e.dropX);
                final y = eventToPixels(e, e.dropY);
                app.throttle.markActive();
                if (dragOverWindowId != windowId) {
                    if (dragOverWindowId != 0) app.events.filesDragLeave(dragOverWindowId);
                    dragOverWindowId = windowId;
                    app.events.filesDragEnter(x, y, -1, windowId);
                }
                else {
                    app.events.filesDragMove(x, y, windowId);
                }
            }
        }
        else if (type == SDL.SDL_EVENT_DROP_FILE) {
            final path = e.dropData;
            if (path != null) {
                if (droppedFiles == null) droppedFiles = [];
                droppedFiles.push(path);
            }
        }
        else if (type == SDL.SDL_EVENT_DROP_COMPLETE) {
            final paths = droppedFiles;
            droppedFiles = null;
            final windowId:Int = Std.int(e.dropWindowID);
            final dragged = dragOverWindowId;
            if (windowId == dragged || windowId == 0) dragOverWindowId = 0;
            if (paths != null && paths.length > 0) {
                if (windowId == 0) {
                    if (appDroppedFiles == null) appDroppedFiles = paths;
                    else for (path in paths) appDroppedFiles.push(path);
                }
                else {
                    app.throttle.markActive();
                    app.events.filesDroppedAt(paths.copy(), eventToPixels(e, e.dropX), eventToPixels(e, e.dropY), windowId);
                    app.events.filesDropped(paths, windowId);
                }
            }
            else if (dragged != 0 && (windowId == dragged || windowId == 0)) {
                // Nothing dropped: the files left the window
                app.throttle.markActive();
                app.events.filesDragLeave(dragged);
            }
        }

    }

    function flushAppDroppedFiles():Void {

        final paths = appDroppedFiles;
        appDroppedFiles = null;
        app.throttle.markActive();
        app.events.filesDropped(paths, 0);

    }

    #end

    var pendingFileDialogs:Array<{id:Int, done:(paths:Array<String>, error:String)->Void}> = [];

    /**
     * Shows a native file dialog without blocking (`SDL_ShowFileDialogWithProperties`,
     * attached to the window: a sheet on macOS).
     *
     * @param kind `SDL.FILE_DIALOG_OPEN_FILE`, `FILE_DIALOG_SAVE_FILE` or `FILE_DIALOG_OPEN_FOLDER`
     * @param title Dialog title, or null
     * @param accept Label of the accept button, or null
     * @param location Initial folder (ending with a path separator) or file path, or null
     * @param filters Flat list of `name, pattern` pairs (pattern: extensions separated by `;`, `*` for all), or null
     * @param many Whether several entries can be chosen (open dialogs)
     * @param done Called on the main thread with the chosen paths (empty when cancelled),
     *             or with null paths and an error message when the dialog could not be shown.
     *             Hidden test windows (`clay_sdl_headless`) never show a dialog: they get a cancellation.
     */
    public function showFileDialog(kind:Int, title:String, accept:String, location:String, filters:Array<String>, many:Bool, done:(paths:Array<String>, error:String)->Void):Void {

        #if clay_sdl_headless
        clay.Runner.runInMain(() -> done([], null));
        #else
        final id = SDL.showFileDialog(window, kind, title, accept, location, filters, many);
        pendingFileDialogs.push({id: id, done: done});
        #end

    }

    function pollFileDialogs():Void {

        var i = 0;
        while (i < pendingFileDialogs.length) {
            final dialog = pendingFileDialogs[i];
            final status = SDL.fileDialogStatus(dialog.id);
            if (status == 0) {
                i++;
                continue;
            }
            pendingFileDialogs.splice(i, 1);
            var paths:Array<String> = null;
            var error:String = null;
            if (status == 1) {
                paths = SDL.fileDialogPaths(dialog.id);
            }
            else if (status == 2) {
                paths = [];
            }
            else {
                error = SDL.fileDialogError(dialog.id);
                if (error == null || error.length == 0) error = 'the file dialog could not be shown';
            }
            SDL.releaseFileDialog(dialog.id);
            dialog.done(paths, error);
        }

    }

    public function setCursorVisible(visible:Bool):Void {

        if (visible) {
            SDL.showCursor();
        }
        else {
            SDL.hideCursor();
        }

    }

    /**
     * Key code produced by the physical key `scanCode` with the current keyboard
     * layout (the letter printed on that key), or 0 if unknown.
     */
    public function keyCodeForScanCode(scanCode:Int):Int {

        return SDL.getKeyFromScancode(scanCode);

    }

    public function setWindowBorderless(borderless:Bool):Void {

        app.config.window.borderless = borderless;
        SDL.setWindowBordered(window, !borderless);
        #if windows
        if (app.config.window.borderlessShadow) {
            // A window with the border of the system keeps its frame as it is
            SDL.setWindowBorderlessShadow(window, borderless);
        }
        #end
        applyWindowResizeBorder();
        #if (mac && !ios)
        if (!borderless && app.config.window.titleBarStyle != 0) {
            // The title bar is created again by AppKit: style it again
            SDL.setWindowTitleBarStyle(window, app.config.window.titleBarStyle, app.config.window.titleBarButtonsX, app.config.window.titleBarButtonsY);
        }
        #end

    }

    inline function clamp(n:Float) return Math.max(0, Math.min(n, 1));

    public function startGamepadRumble(gamepadId:Int, lowFrequency:Float, highFrequency:Float, duration: Float) {

        var _gamepad = gamepads.get(gamepadId);
        if (_gamepad == null || !SDL.gamepadHasRumble(_gamepad)) return;

        var low:UInt16 = Std.int(0xffff * clamp(lowFrequency));
        var high:UInt16 = Std.int(0xffff * clamp(highFrequency));

        SDL.rumbleGamepad(_gamepad, low, high, Std.int(duration * 1000));

    }

    public function stopGamepadRumble(gamepadId:Int) {

        var _gamepad = gamepads.get(gamepadId);
        if (_gamepad == null || !SDL.gamepadHasRumble(_gamepad)) return;
        SDL.rumbleGamepad(_gamepad, 0, 0, 1);

    }

    public function getGamepadName(index:Int):String {

        var deviceIndex = gamepadInstanceIds.exists(index) ? gamepadInstanceIds.get(index) : index;
        return SDL.getGamepadNameForID(deviceIndex);

    }

    public function setWindowFullscreen(fullscreen:Bool):Bool {

        #if mac
        if (SDL.isWindowInFullscreenSpace(window) && !isSdlFullscreen) {
            Log.debug('Clay / Ignore fullscreen setting because already using mac space fullscreen.');
            return fullscreen;
        }
        #end

        if (app.config.window.fullscreen == fullscreen) {
            // Ignore, same setting as previous
            return true;
        }

        isSdlFullscreen = fullscreen;
        app.config.window.fullscreen = fullscreen;

        // Let SDL restore/resize the window itself, even if DPI changes in the process
        SDL.setDpiChangeHandlerBypass(true);
        var result = SDL.setWindowFullscreen(window, fullscreen);
        SDL.setDpiChangeHandlerBypass(false);
        return result;

    }

    #if (clay_native_sync_objects || clay_native_unfocused_sync_objects)
    /// OpenGL ES 3.0 sync object constants
    static final GL_SYNC_GPU_COMMANDS_COMPLETE = 0x9117;
    static final GL_TIMEOUT_EXPIRED = 0x911B;
    #end

    public function windowSwap() {

        #if android
        // Paused: SDL has put the GL context aside, and lets one more frame run before
        // it blocks the loop. There is no surface to present to.
        if (mobileInBackground) return;
        #end

        // The swap can block in the driver until vsync, without ever
        // reaching a GC safe point: declare it GC-free so a collection
        // requested by another thread (e.g. a concurrent GC pause) never
        // has to wait up to a whole frame for this thread. GC-side values
        // are resolved before entering the zone; the driver call itself
        // only touches native memory.
        #if (gles_angle && ios)
        var eglDisplay = _eglDisplay;
        var eglSurface = _eglSurface;
        cpp.vm.Gc.enterGCFreeZone();
        untyped __cpp__('eglSwapBuffers({0}, {1})', eglDisplay, eglSurface);
        cpp.vm.Gc.exitGCFreeZone();
        #else
        var window = this.window;
        #if clay_present_probe
        PresentProbe.set(PresentProbe.MAIN_SWAP_START, Timestamp.now());
        #end
        #if cpp cpp.vm.Gc.enterGCFreeZone(); #end
        SDL.GL_SwapWindow(window);
        #if cpp cpp.vm.Gc.exitGCFreeZone(); #end
        #if clay_present_probe
        PresentProbe.set(PresentProbe.MAIN_SWAP_END, Timestamp.now());
        #end
        #end

        #if (clay_dwm_flush && windows)
        // Apply DwmFlush() after SwapBuffers for reliable windowed vsync on Windows
        // (its return is the vsync signal a frame pacing on Windows would anchor on:
        // see `waitDrawableFirst`, nothing is paced here for now)
        if (dwmFlushAvailable && !app.config.window.fullscreen) {
            dwmFlush();
        }
        #end

        #if (clay_native_sync_objects || clay_native_unfocused_sync_objects)
        #if clay_native_unfocused_sync_objects
        if (!windowFocused) {
        #end
            untyped __cpp__('GLsync fenceSyncResult = glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0)');
            if (untyped __cpp__('fenceSyncResult != 0')) {
                var result:Int = GL_TIMEOUT_EXPIRED;
                while (result == GL_TIMEOUT_EXPIRED) {
                    result = untyped __cpp__('glClientWaitSync(fenceSyncResult, 0, 0)'); // Non-blocking poll
                    if (result == GL_TIMEOUT_EXPIRED) {
                        Sys.sleep(0.0001); // Sleep 0.1ms between polls
                    }
                    // Continue until GL_ALREADY_SIGNALED or GL_CONDITION_SATISFIED
                }
                untyped __cpp__('glDeleteSync(fenceSyncResult)');
            }
        #if clay_native_unfocused_sync_objects
        }
        #end
        #end

    }

    /**
     * Period of the display the window is on, in seconds (read again after the window
     * changed display or the display changed mode). 1/60 when the display does not tell.
     */
    function refreshPeriod():Float {

        if (displayPeriodDirty) {
            displayPeriodDirty = false;
            var rate:Float = SDL.getWindowRefreshRate(window);
            displayPeriod = rate > 1 ? 1.0 / rate : 0;
        }
        return displayPeriod > 0 ? displayPeriod : 1.0 / 60;

    }

    #if ((mac || ios || tvos) && gles_angle)
    /**
     * Sets the number of drawables of the Metal layer ANGLE renders to
     * (`config.render.maxDrawables`: 2 or 3, 0 or less leaves the layer alone).
     */
    function applyMaxDrawables():Void {

        maxDrawablesDirty = false;
        var count = app.config.render.maxDrawables;
        appliedMaxDrawables = count;
        #if (ios || tvos)
        // The loop is a display link callback there: with two drawables the wait for
        // the drawable blocks inside the callback, which then misses every other
        // vsync (measured on an iPhone 14: 30 frames per second instead of 60)
        return;
        #end
        if (count <= 0) return;
        var layers = SDL.setWindowMaxDrawables(window, count);
        Log.debug('SDL / max drawables: ' + (count <= 2 ? 2 : 3) + ' (metal layers: ' + layers + ')');

    }
    #end

    /**
     * Whether an event makes an idle loop tick at once. Keys, text and buttons do. Motion
     * (mouse, wheel, axis, finger moves) and everything else wait for the end of the period:
     * a mouse reporting at 1000 Hz must not make the loop tick faster than the display.
     */
    inline function isDiscreteEvent(type:Int):Bool {

        return type == SDL.SDL_EVENT_KEY_DOWN
            || type == SDL.SDL_EVENT_KEY_UP
            || type == SDL.SDL_EVENT_TEXT_INPUT
            || type == SDL.SDL_EVENT_TEXT_EDITING
            || type == SDL.SDL_EVENT_MOUSE_BUTTON_DOWN
            || type == SDL.SDL_EVENT_MOUSE_BUTTON_UP
            || type == SDL.SDL_EVENT_GAMEPAD_BUTTON_DOWN
            || type == SDL.SDL_EVENT_GAMEPAD_BUTTON_UP
            || type == SDL.SDL_EVENT_JOYSTICK_BUTTON_DOWN
            || type == SDL.SDL_EVENT_JOYSTICK_BUTTON_UP
            || type == SDL.SDL_EVENT_FINGER_DOWN
            || type == SDL.SDL_EVENT_FINGER_UP
            || type == SDL.SDL_EVENT_QUIT;

    }

    #if !(ios || tvos)
    /**
     * Idle (the last frame was not rendered): waits for an event until the next tick is
     * due. Returns as soon as an event is in the queue: the loop polls it, then ticks at
     * once for a discrete event, or comes back here for the rest of the period.
     */
    function waitWhileIdle():Void {

        if (idleDeadline == IdleThrottle.SLEEP) {
            // Asleep (`config.hiddenSleepDelay`): no tick until an event comes (an OS
            // event, or the wake event of work posted from another thread). -1: no timeout
            SDL.waitEventTimeout(-1);
            return;
        }

        var remaining = idleDeadline - Timestamp.now();
        if (remaining >= 0.001) {
            if (remaining > 1.0) remaining = 1.0;
            SDL.waitEventTimeout(Std.int(remaining * 1000));
        }
        else if (remaining > 0) {
            // `Sys.sleep` enters a GC free zone by itself
            Sys.sleep(remaining);
        }

    }
    #end

    /**
     * While idle, after the events were polled: whether to tick now. At the end of the
     * period, or before it for a discrete event, at most once per period.
     */
    function idleTickDue():Bool {

        var now = Timestamp.now();
        var discrete = idleDiscreteEvent;
        idleDiscreteEvent = false;
        if (now >= idleDeadline) return true;
        // With a fixed update rate, the ticks stay on their clock (`Clay.shouldUpdate`)
        if (discrete && app.config.updateRate <= 0 && now - lastEarlyTick >= refreshPeriod()) {
            lastEarlyTick = now;
            return true;
        }
        return false;

    }

    /** A tick was made (at `tickTime`) and its render was skipped or not. */
    function updateIdle(skipped:Bool, tickTime:Float):Void {

        // Throttled (`config.idleUpdateRate`, off by default: 0 then)
        var interval = app.throttleInterval(Timestamp.now(), !skipped);

        if (!skipped && interval <= 0) {
            idle = false;
            return;
        }
        idle = true;
        if (app.config.updateRate > 0) {
            idleDeadline = app.nextTick + timestampStart;
        }
        else {
            idleDeadline = tickTime + refreshPeriod();
        }
        idleBaseDeadline = idleDeadline;
        if (interval > 0) {
            idleDeadline = IdleThrottle.deadline(idleBaseDeadline, tickTime, interval, app.nextWorkDelay);
        }

    }

    #if clay_wait_drawable_first

    function syncPacingConfig():Void {

        var render = app.config.render;
        var gate = drawableWaitGate;
        gate.slowFrames = render.waitDrawableFirstSlowFrames;
        gate.fastFrames = render.waitDrawableFirstFastFrames;
        gate.backoffCap = render.waitDrawableFirstBackoffCap;
        var pacer = framePacer;
        // No pacing with a fixed update rate (the ticks have their own clock), nor where
        // the loop is a display link callback (iOS): sleeping there would hold the run loop
        pacer.enabled = #if (ios || tvos) false #else render.framePacing && app.config.updateRate <= 0 #end;
        pacer.floor = render.framePacingFloor;
        pacer.multiple = render.framePacingMultiple;
        pacer.window = render.framePacingWindow;
        pacer.minWindow = render.framePacingMinWindow;
        pacer.nominalPeriod = refreshPeriod();

    }

    /**
     * Start of a frame that follows a presented frame: waits for the drawable now (a clear
     * of the screen takes it, see `GLGraphicsDriver.clearScreenForDrawable`), before the
     * input is read, then sleeps as long as the frame pacing allows.
     *
     * Not done while idle (the drawable is free, there is nothing to wait for), nor while
     * frames are slow (`DrawableWaitGate`): the loop is then the same as without this.
     *
     * Windows: nothing to invert there, the wait is in the present at the end of the loop
     * (and in `DwmFlush`). A pacing anchored on the return of `dwmFlush()` in `windowSwap`
     * would plug in here: give that return to `framePacer.acquired()` and sleep the same way.
     */
    function waitDrawableFirst():Void {

        var render = app.config.render;
        var gate = drawableWaitGate;
        if (!render.waitDrawableFirst || !render.vsync || !gate.active || app.hasShutdown || !app.config.runtime.autoSwap) return;
        #if ios
        if (mobileInBackground) return;
        #end

        syncPacingConfig();

        var color = render.defaultClear;
        var start = Timestamp.now();
        app.graphics.clearScreenForDrawable(color.r, color.g, color.b, color.a);
        var end = Timestamp.now();
        waitedDrawableFirst = true;
        #if clay_present_probe
        PresentProbe.set(PresentProbe.WAIT_START, start);
        PresentProbe.set(PresentProbe.WAIT_END, end);
        #end

        // The wait is expected to block from the second frame in a row that waits first
        // (the first one after an idle period finds its drawable free)
        gate.waitDone(end - start > clay.FramePacer.BLOCKED_WAIT, windowFocused && lastFrameWaitedFirst);
        if (gate.disabled) {
            if (!drawableWaitOffLogged) {
                drawableWaitOffLogged = true;
                Log.info('SDL / the wait for the drawable does not block at the start of the frame: wait first and frame pacing are off');
            }
            return;
        }

        if (windowHidden) {
            // Not shown yet, or hidden since: the waits of a window that is not on screen
            // do not follow the display (measured: they return about every 8.3 ms, with
            // the display in a 60 Hz mode as in a 120 Hz one), so they are no vsync signal
            framePacer.interrupt();
            return;
        }

        var until = framePacer.acquired(start, end);
        #if clay_present_probe
        PresentProbe.set(PresentProbe.PACE_UNTIL, until);
        #end
        if (until > 0) {
            var remaining = until - Timestamp.now();
            if (remaining < 0.05) {
                // One sleep, no spinning. A sleep wakes up late, by an amount that is steady on
                // a given system (about 1 ms on macOS): the sleep is shortened by the largest
                // lateness seen lately, so the wake up lands on the target. What is left of
                // the error is what the floor of the margin is for. `Sys.sleep` enters a GC
                // free zone by itself (wrapping it in one crashes hxcpp)
                var sleepFor = remaining - pacingSleepLateness;
                if (sleepFor > 0) {
                    var asked = Timestamp.now() + sleepFor;
                    Sys.sleep(sleepFor);
                    var late = Timestamp.now() - asked;
                    #if clay_present_probe
                    PresentProbe.set(PresentProbe.SLEEP_ASKED, sleepFor);
                    PresentProbe.set(PresentProbe.SLEEP_REAL, sleepFor + late);
                    #end
                    if (late < 0) late = 0;
                    else if (late > PACING_SLEEP_LATENESS_MAX) late = PACING_SLEEP_LATENESS_MAX;
                    // Up at once, down slowly (a tenth of the gap per frame)
                    if (late > pacingSleepLateness) pacingSleepLateness = late;
                    else pacingSleepLateness += (late - pacingSleepLateness) * 0.1;
                }
            }
        }

    }

    #if clay_present_probe
    /** The frame is over: what the pacer and the gate believe, and the state of the windows. */
    function commitPresentProbe(swapped:Bool):Void {

        var pacer = framePacer;
        var gate = drawableWaitGate;
        PresentProbe.set(PresentProbe.WORK_START, frameWorkStart);
        PresentProbe.set(PresentProbe.FRAME_END, lastFrameTime);
        PresentProbe.flag(PresentProbe.SWAPPED, swapped);
        PresentProbe.flag(PresentProbe.WAITED_FIRST, waitedDrawableFirst);
        PresentProbe.set(PresentProbe.PERIOD, pacer.period);
        PresentProbe.set(PresentProbe.NOMINAL, pacer.nominalPeriod);
        PresentProbe.set(PresentProbe.LOCKED, pacer.locked);
        PresentProbe.set(PresentProbe.MARGIN, pacer.margin);
        PresentProbe.set(PresentProbe.WORST_WORK, pacer.worstWork);
        PresentProbe.set(PresentProbe.MISSES, pacer.misses);
        PresentProbe.set(PresentProbe.PACED_MISSES, pacer.pacedMisses);
        PresentProbe.set(PresentProbe.BLOCKED_FRAMES, pacer.blockedFrames);
        PresentProbe.set(PresentProbe.PACED_FRAMES, pacer.pacedFrames);
        PresentProbe.flag(PresentProbe.PACER_OFF, pacer.offUntil > 0);
        PresentProbe.flag(PresentProbe.GATE_ACTIVE, gate.active);
        PresentProbe.flag(PresentProbe.GATE_DISABLED, gate.disabled);
        PresentProbe.set(PresentProbe.GATE_DROPS, gate.drops);
        PresentProbe.flag(PresentProbe.FOCUSED, windowFocused);
        PresentProbe.flag(PresentProbe.WINDOW_HIDDEN, windowHidden);
        var occluded = app.windowOccluded ? 1 : 0;
        #if ((mac || windows || linux) && !(ios || tvos || android))
        for (i in 0...extraWindows.length) {
            if (extraWindows[i].occluded) occluded |= 1 << (i + 1);
        }
        #end
        PresentProbe.set(PresentProbe.OCCLUDED, occluded);
        PresentProbe.currentWindow = 0;
        PresentProbe.commit();

    }
    #end

    /** How late the pacing sleep woke up lately, in seconds: taken off the next sleeps. */
    var pacingSleepLateness:Float = 0.001;

    /** A sleep later than this is an accident (the system was busy), not a lateness to learn. */
    static inline final PACING_SLEEP_LATENESS_MAX:Float = 0.003;


    /** A frame was presented: its work time feeds the pacing and the slow frame rule. */
    function framePresented(now:Float):Void {

        syncPacingConfig();
        var pacer = framePacer;
        var work = now - frameWorkStart - app.graphics.screenClearTime;
        #if clay_present_probe
        PresentProbe.set(PresentProbe.WORK, work);
        PresentProbe.set(PresentProbe.CLEAR_TIME, app.graphics.screenClearTime);
        #end
        if (!waitedDrawableFirst) pacer.interrupt();
        pacer.frameDone(work, now);
        var period = pacer.period > 0 ? pacer.period : refreshPeriod();
        drawableWaitGate.frameDone(work, pacer.deadline(period), period, now);
        presented = true;
        lastFrameWaitedFirst = waitedDrawableFirst;

    }

    #end

    function loop(_) {

        var doUpdate = false;
        var skipped = false;

        inline function _loop() {

            #if !(ios || tvos)
            if (idle) waitWhileIdle();
            #end

            #if ((mac || ios || tvos) && gles_angle)
            if (maxDrawablesDirty || appliedMaxDrawables != app.config.render.maxDrawables) applyMaxDrawables();
            #if (mac && !(ios || tvos))
            if (extraWindows.length > 0) applyExtraWindowsMaxDrawables();
            #end
            #end

            #if clay_wait_drawable_first
            if (presented) {
                presented = false;
                waitDrawableFirst();
            }
            frameWorkStart = Timestamp.now();
            app.graphics.screenClearTime = 0;
            #end

            while (SDL.pollEvent(_sdlEvent)) {

                #if (mac && !ios)
                if (hasMenuCallbackError) rethrowMenuCallbackError();
                #end

                var e = new SDLEvent(_sdlEvent);
                currentSdlEvent = e;

                // Work posted from another thread (see `wake()`)
                if (SDL.isWakeEvent(_sdlEvent)) {
                    app.throttle.markActive();
                    currentSdlEvent = null;
                    continue;
                }

                if (idle && isDiscreteEvent(e.type)) idleDiscreteEvent = true;

                app.events.sdlEvent(cast _sdlEvent);

                handleInputEvent(e);
                handleWindowEvent(e);

                if (e.type == SDL.SDL_EVENT_QUIT) {
                    app.emitQuit();
                }
                #if ((mac || windows || linux) && !(ios || tvos || android))
                else if (extraWindows.length > 0 && e.type == SDL.SDL_EVENT_WINDOW_CLOSE_REQUESTED && Std.int(e.windowID) == mainSdlWindowId) {
                    // SDL no longer sends the quit event itself (see `createWindow`)
                    if (quitOnMainWindowClose && SDL.quitOnLastWindowCloseWanted()) app.emitQuit();
                }
                #end
                else if (e.type == SDL.SDL_EVENT_SYSTEM_THEME_CHANGED) {
                    handleSystemThemeChange();
                }

                #if ((mac || windows || linux) && !(ios || tvos || android))
                if (e.type == SDL.SDL_EVENT_DROP_FILE || e.type == SDL.SDL_EVENT_DROP_BEGIN || e.type == SDL.SDL_EVENT_DROP_COMPLETE || e.type == SDL.SDL_EVENT_DROP_POSITION) {
                    handleDropEvent(e);
                }
                #end

                currentSdlEvent = null;

            }

            #if ((mac || windows || linux) && !(ios || tvos || android))
            if (appDroppedFiles != null) flushAppDroppedFiles();
            #end

            #if (mac && !ios)
            // Scroll events without deltas that came after the last wheel event
            SDL.flushScrollPhases();
            emitLoneScrollPhases();
            if (menuBarInstalled) {
                // Every key down pumped so far was delivered
                SDL.clearMenuKeyEquivalents();
            }
            if (hasMenuCallbackError) rethrowMenuCallbackError();
            if (autoHideScrollbarsRead) pollAutoHideScrollbars();
            #end

            if (pendingFileDialogs.length > 0) {
                pollFileDialogs();
            }

            // Throttled and something happened: the next tick comes as without the throttle
            if (idle && app.throttle.activityPending && idleDeadline > idleBaseDeadline) {
                idleDeadline = idleBaseDeadline;
            }

            #if (mac && !ios)
            // A resampled scroll still has steps to give: the loop keeps going
            if (wheelResampler != null && wheelResampler.active) app.throttle.markActive();
            #end

            var newTimestamp = timestamp();
            doUpdate = (!idle || idleTickDue()) && app.shouldUpdate(newTimestamp);
            if (doUpdate) {
                #if (mac && !ios)
                if (wheelResampler != null) sampleWheel();
                #end
                #if clay_present_probe
                PresentProbe.set(PresentProbe.EVENTS_END, Timestamp.now());
                #end
                app.emitTick(newTimestamp);
                #if clay_present_probe
                PresentProbe.set(PresentProbe.TICK_END, Timestamp.now());
                #end
                app.renderSkipped = false;
                app.emitRender();
                // The app drew nothing: nothing to present, and the loop goes idle
                skipped = app.renderSkipped;
                updateIdle(skipped, newTimestamp + timestampStart);

                #if (mac || windows || linux)
                // The rate while unfocused is `config.idleUpdateRate` (the former define
                // `clay_unfocused_native_sleep_after_render` is gone: nothing set it)
                #if clay_native_sleep_after_render
                var spent = Timestamp.now() - lastFrameTime;
                if (spent < minFrameTime) Sys.sleep(minFrameTime - spent);
                #end
                #end
            } else {
                #if !clay_native_no_tick_sleep
                #if (ios || tvos)
                Sys.sleep(0.0001);
                #else
                // While idle the loop sleeps in `waitWhileIdle`
                if (!idle) Sys.sleep(0.0001);
                #end
                #end
            }

            #if clay_wait_drawable_first
            var swapped = false;
            #end

            if (app.config.runtime.autoSwap && !app.hasShutdown) {

                #if ios
                // iOS doesn't like it when we send GPU commands when app is in background
                if (!mobileInBackground) {
                #end
                    if (doUpdate && !skipped) {
                        #if clay_present_probe
                        PresentProbe.set(PresentProbe.PRESENT_START, Timestamp.now());
                        #end
                        #if ((mac || windows || linux) && !(ios || tvos || android))
                        // The windows made current during the frame, then the main one
                        if (extraWindows.length == 0 && !swapIntervalDirty || presentExtraWindows()) windowSwap();
                        #else
                        windowSwap();
                        #end
                        if (showWindowAfterFrame) showWindow();
                        #if clay_wait_drawable_first
                        swapped = true;
                        #end
                    }
                #if ios
                }
                #end
            }

            #if ((mac || windows || linux) && !(ios || tvos || android))
            // Nothing was presented: the next frame still starts with the main window current
            if (doUpdate && extraWindows.length > 0) endExtraWindowsFrame();
            #end

            #if (mac && !ios)
            if (debugResize && doUpdate && Timestamp.now() < debugResizeUntil) {
                debugResizeLog('frame ' + (skipped ? 'skipped' : 'drawn') + (idle ? ' idle' : ''));
            }
            #end

            if (doUpdate) {
                lastFrameTime = Timestamp.now();
                #if clay_wait_drawable_first
                if (swapped) {
                    framePresented(lastFrameTime);
                }
                else {
                    // Nothing presented: the chain of drawable waits is broken
                    framePacer.interrupt();
                    lastFrameWaitedFirst = false;
                }
                #if clay_present_probe
                commitPresentProbe(swapped);
                #end
                waitedDrawableFirst = false;
                #end
            }

        }

        if (app.config.runtime.uncaughtErrorHandler != null) {
            try {
                _loop();
            } catch (e:Dynamic) {
                app.config.runtime.uncaughtErrorHandler(e);
            }
        } else {
            _loop();
        }

    }

/// More windows than the main one

    /** The id SDL gave to the main window (the `windowId` of its events). */
    var mainSdlWindowId:Int = 0;

    override public function mainWindowId():Int {

        return mainSdlWindowId;

    }

    /**
     * While other windows are open, a request to close the main window
     * quits the app, as closing its only window does. An app whose windows
     * are equals (each one a document) turns this off: the request is then
     * only told (`CLOSE` with the id of the main window), and the app hides
     * the main window or quits by itself.
     */
    public var quitOnMainWindowClose:Bool = true;

    /**
     * The SDL window behind a window id (the main window, or a window opened with
     * `createWindow`), or null when there is no such window. For the calls of SDL that take
     * a window (`SDL.startTextInput`, `SDL.setTextInputArea`...).
     */
    public function sdlWindowOf(windowId:Int):SDLWindowPointer {

        if (windowId == mainSdlWindowId) return window;
        #if ((mac || windows || linux) && !(ios || tvos || android))
        final extra = extraWindowOf(windowId);
        if (extra != null) return extra.window;
        #end
        return null;

    }

    #if ((mac || windows || linux) && !(ios || tvos || android))

    /** The windows opened with `createWindow`, in the order they were opened. */
    var extraWindows:Array<SDLExtraWindow> = [];

    /**
     * True from the first `createWindow`: the events then carry ids that are not the one of
     * the main window. Stays true once every other window is closed, as the queue can still
     * hold events of a window that was destroyed.
     */
    var multiWindowUsed:Bool = false;

    /** The window the GL context is current on when it is not the main one. */
    var currentExtraWindow:SDLExtraWindow = null;

    /**
     * The swap interval of the main window has to be set again: the interval of another
     * window was set since (on some systems the interval belongs to the context, on others
     * to the drawable), or the last other window was closed.
     */
    var swapIntervalDirty:Bool = false;

    /** Counts the focus changes: the window with the highest `focusOrder` got the focus last. */
    var focusCounter:Int = 0;

    var mainFocusOrder:Int = 0;

    var windowIdCandidates:Array<Int> = [];

    function extraWindowOf(windowId:Int):SDLExtraWindow {

        for (i in 0...extraWindows.length) {
            final extra = extraWindows[i];
            if (extra.id == windowId) return extra;
        }
        return null;

    }

    function extraWindowWithParent(parentId:Int):SDLExtraWindow {

        for (i in 0...extraWindows.length) {
            final extra = extraWindows[i];
            if (extra.parentId == parentId) return extra;
        }
        return null;

    }

    override public function supportsMultipleWindows():Bool {

        return true;

    }

    override public function windowExists(windowId:Int):Bool {

        return windowId == mainSdlWindowId || extraWindowOf(windowId) != null;

    }

    override public function windowIds():Array<Int> {

        final ids = [mainSdlWindowId];
        for (extra in extraWindows) ids.push(extra.id);
        return ids;

    }

    /**
     * Opens one more window. It gets no GL context of its own: the context of the main
     * window is made current on it when the app draws to it (`makeWindowCurrent`), so the
     * textures, shaders and buffers of the app are the same in every window.
     */
    override public function createWindow(config:WindowConfig):Int {

        if (window == null || gl.isNull()) {
            return -1;
        }

        var parent:SDLWindowPointer = null;
        if (config.parentWindowId != -1) {
            parent = sdlWindowOf(config.parentWindowId);
            if (parent == null) {
                Log.warning('SDL / create window: no parent window with id ${config.parentWindowId}');
            }
        }

        // Same flags as the main window. The GL attributes set for the main window are
        // still the ones SDL uses, so the new window gets the same pixel format, which is
        // what lets the one context draw to both.
        var flags:UInt32 = SDL.SDL_WINDOW_OPENGL | SDL.SDL_WINDOW_HIGH_PIXEL_DENSITY;
        if (config.resizable) flags |= SDL.SDL_WINDOW_RESIZABLE;
        if (config.borderless) flags |= SDL.SDL_WINDOW_BORDERLESS;

        var createWidth:Int = config.width;
        var createHeight:Int = config.height;
        if (windowCoordsArePixels #if clay_no_display_scale && SDL.getCurrentVideoDriver() == 'windows' #end) {
            // Window coordinates are pixels: the size asked (logical) is scaled with the
            // scale of the display of the parent, or of the primary display
            var contentScale:Float = parent != null ? SDL.getWindowDisplayScale(parent) : SDL.getDisplayContentScale(SDL.getPrimaryDisplay());
            if (contentScale <= 0) contentScale = 1.0;
            createWidth = Math.round(config.width * contentScale);
            createHeight = Math.round(config.height * contentScale);
        }

        // Created hidden: shown below, once it is set up
        final sdlWindow = SDL.createExtraWindow(
            config.title != null ? config.title : 'clay app',
            config.x, config.y,
            createWidth, createHeight,
            flags,
            config.utility, config.alwaysOnTop, config.focusable, config.transparent,
            parent
        );

        if (sdlWindow == null) {
            Log.warning('SDL / failed to create window: ${SDL.getError()}');
            return -1;
        }

        final extra = new SDLExtraWindow();
        extra.window = sdlWindow;
        extra.id = SDL.getWindowID(sdlWindow);
        extra.resizable = config.resizable;
        extra.borderless = config.borderless;
        extra.borderlessShadow = config.borderlessShadow;
        extra.focusable = config.focusable;
        extra.utility = config.utility;
        extra.alwaysOnTop = config.alwaysOnTop;
        extra.parentId = parent != null ? config.parentWindowId : -1;
        extra.titleBarStyle = config.titleBarStyle;
        extra.titleBarButtonsX = config.titleBarButtonsX;
        extra.titleBarButtonsY = config.titleBarButtonsY;
        extra.minW = config.minWidth > 0 ? config.minWidth : 0;
        extra.minH = config.minHeight > 0 ? config.minHeight : 0;

        if (extraWindows.length == 0) {
            // SDL quits the app when the last window that is shown asks to close. From now
            // on a close request is only told to the app, which decides (see the loop for
            // the main window)
            SDL.setQuitOnLastWindowClose(false);
        }
        multiWindowUsed = true;
        extraWindows.push(extra);

        if (extra.minW > 0 || extra.minH > 0) {
            applyExtraWindowMinimumSize(extra);
        }

        #if mac
        if (extra.titleBarStyle != 0) {
            SDL.setWindowTitleBarStyle(sdlWindow, extra.titleBarStyle, extra.titleBarButtonsX, extra.titleBarButtonsY);
        }
        #end

        #if !clay_no_display_scale
        if (windowCoordsArePixels) {
            // The window may be on a display with another scale than the one guessed above
            resizeSdlWindowToLogicalSize(sdlWindow, config.width, config.height);
        }
        // Keep the logical window size when its DPI changes (windows only)
        SDL.installDpiChangeHandler(sdlWindow);
        #end

        #if windows
        if (extra.borderless && extra.borderlessShadow) {
            SDL.setWindowBorderlessShadow(sdlWindow, true);
        }
        #end
        applyExtraWindowResizeBorder(extra);

        updateExtraWindowMetrics(extra);
        SDL.getWindowPosition(sdlWindow, _sdlPoint);
        extra.posX = _sdlPoint.x;
        extra.posY = _sdlPoint.y;

        Log.debug('SDL / created window with id: ${extra.id} x=${extra.posX} y=${extra.posY} pixels=${extra.w}x${extra.h} pixelDensity=${extra.pixelDensity}');

        if (!config.startsHidden) {
            showExtraWindow(extra);
        }

        return extra.id;

    }

    override public function destroyWindow(windowId:Int):Void {

        final extra = extraWindowOf(windowId);
        if (extra == null) return;

        // SDL destroys the windows a window is the parent of along with it: they are
        // closed here first, so that what is kept for them is dropped as well
        var child = extraWindowWithParent(windowId);
        while (child != null) {
            destroyWindow(child.id);
            child = extraWindowWithParent(windowId);
        }

        if (currentExtraWindow == extra) {
            // SDL unbinds the GL context when the window it is current on is destroyed
            currentExtraWindow = null;
            SDL.GL_MakeCurrent(window, gl);
            swapIntervalDirty = true;
        }

        extraWindows.remove(extra);
        SDL.destroyExtraWindow(extra.window);
        extra.window = null;

        if (extraWindows.length == 0) {
            // Back to an app with its main window only
            SDL.setQuitOnLastWindowClose(true);
            // The swap interval of the main window is set again at the end of the frame
            swapIntervalDirty = true;
        }
        syncAppVisibility();

    }

    /**
     * What is drawn to the default framebuffer now goes to this window. Nothing is
     * presented here: the windows made current during a frame are presented at its end
     * (`presentExtraWindows`), after which the main window is current again.
     */
    override public function makeWindowCurrent(windowId:Int):Void {

        if (windowId == mainSdlWindowId) {
            if (currentExtraWindow != null) {
                currentExtraWindow = null;
                SDL.GL_MakeCurrent(window, gl);
            }
            #if clay_present_probe
            PresentProbe.currentWindow = 0;
            #end
            return;
        }

        final extra = extraWindowOf(windowId);
        if (extra == null) return;
        #if clay_present_probe
        PresentProbe.currentWindow = 1 + extraWindows.indexOf(extra);
        #end

        extra.drawn = true;
        if (currentExtraWindow != extra) {
            currentExtraWindow = extra;
            SDL.GL_MakeCurrent(extra.window, gl);
        }

    }

    override public function currentWindowId():Int {

        return currentExtraWindow != null ? currentExtraWindow.id : mainSdlWindowId;

    }

    /**
     * End of a frame that is presented: presents the other windows that were made current
     * during the frame, then makes the main window current again. Returns whether the main
     * window is to be presented as well (by the caller, the way it always was).
     *
     * Blocking swaps add up: with the swap interval of the app on every window, each
     * window waits for its own vertical sync and the frame rate is divided by the number
     * of windows. So one window paces the frame, with the swap interval the app asked for,
     * and the others are presented without waiting (interval 0). The pacing window is the
     * main window when it is shown, else the first other window that is shown and was
     * drawn. A window that is hidden or minimized is not presented at all (presenting a
     * minimized window slows every window down).
     *
     * macOS with ANGLE Metal: a swap never blocks there (the wait is in the first draw call
     * that needs the next drawable of a window), and interval 0 turns the display sync of
     * the layer off. A layer presented without it is shown out of step with the display,
     * and the drawable of the pacing window then comes back early or late (measured with
     * four windows at 60 Hz: a standard deviation of 1.0 to 1.3 ms around the vsync, some
     * returns 7 ms off, against 0.06 ms with every layer in sync). So the windows on the
     * display of the pacing window keep the interval of the app: their drawables come back
     * at the vsync the loop already waits for, and nothing adds up (measured: no draw call
     * waits). A window on another display is presented without waiting, as before: its
     * vsyncs are not those of the pacing window. So is a window the system tells is
     * covered: nothing says when the drawables of a layer that is not shown come back.
     */
    function presentExtraWindows():Bool {

        final interval:Int = app.config.render.vsync ? 1 : 0;

        // A main window about to be shown after this frame (`showWindowAfterNextFrame`)
        // needs its frame
        final mainShown = showWindowAfterFrame || (SDL.windowState(window) & (SDL.WINDOW_STATE_HIDDEN | SDL.WINDOW_STATE_MINIMIZED)) == 0;

        var pacing:SDLExtraWindow = null;
        var presentedOne = false;
        #if (mac && gles_angle)
        var pacingDisplay:SDLDisplayID = (interval != 0 && mainShown) ? SDL.getDisplayForWindow(window) : 0;
        #end
        for (i in 0...extraWindows.length) {
            final extra = extraWindows[i];
            if (!extra.drawn) continue;
            extra.drawn = false;
            if ((SDL.windowState(extra.window) & (SDL.WINDOW_STATE_HIDDEN | SDL.WINDOW_STATE_MINIMIZED)) != 0) continue;
            if (!mainShown && pacing == null) {
                pacing = extra;
                #if (mac && gles_angle)
                if (interval != 0) pacingDisplay = SDL.getDisplayForWindow(extra.window);
                #end
            }
            var extraInterval:Int = extra == pacing ? interval : 0;
            #if (mac && gles_angle)
            if (interval != 0 && extra != pacing && !extra.occluded && SDL.getDisplayForWindow(extra.window) == pacingDisplay) extraInterval = interval;
            #end

            #if clay_present_probe
            final probeStart = Timestamp.now();
            #end
            SDL.GL_MakeCurrent(extra.window, gl);
            // After the context is made current: the interval is the one of what is current
            SDL.GL_SetSwapInterval(extraInterval);
            #if clay_present_probe
            final probeSetup = Timestamp.now();
            #end
            swapSdlWindow(extra.window);
            #if clay_present_probe
            PresentProbe.extraSwapped(probeSetup - probeStart, Timestamp.now() - probeSetup);
            #end
            presentedOne = true;
        }

        if (presentedOne || currentExtraWindow != null) {
            currentExtraWindow = null;
            SDL.GL_MakeCurrent(window, gl);
        }
        if (presentedOne || swapIntervalDirty) {
            swapIntervalDirty = false;
            SDL.GL_SetSwapInterval(pacing == null ? interval : 0);
        }
        #if clay_present_probe
        PresentProbe.set(PresentProbe.EXTRA_END, Timestamp.now());
        #end

        // While another window paces the frame, a main window that is hidden or minimized
        // is not presented either. Without such a window it is presented as it always was.
        return pacing == null;

    }

    /** End of a frame, presented or not: the next one starts with the main window current. */
    function endExtraWindowsFrame():Void {

        for (i in 0...extraWindows.length) {
            extraWindows[i].drawn = false;
        }
        if (currentExtraWindow != null) {
            currentExtraWindow = null;
            SDL.GL_MakeCurrent(window, gl);
        }

    }

    function swapSdlWindow(sdlWindow:SDLWindowPointer):Void {

        // Like `windowSwap`: the swap can block in the driver without reaching a GC safe point
        cpp.vm.Gc.enterGCFreeZone();
        SDL.GL_SwapWindow(sdlWindow);
        cpp.vm.Gc.exitGCFreeZone();

    }

    #if (mac && gles_angle)
    /** Sets the drawable count of the Metal layers of the other windows (see `applyMaxDrawables`). */
    function applyExtraWindowsMaxDrawables():Void {

        final count = app.config.render.maxDrawables;
        for (i in 0...extraWindows.length) {
            final extra = extraWindows[i];
            if (!extra.maxDrawablesDirty && extra.appliedMaxDrawables == count) continue;
            extra.maxDrawablesDirty = false;
            extra.appliedMaxDrawables = count;
            if (count > 0) SDL.setWindowMaxDrawables(extra.window, count);
        }

    }
    #end

    /** Shows a window opened with `createWindow`. Hidden test windows (`clay_sdl_headless`) are never shown. */
    function showExtraWindow(extra:SDLExtraWindow):Void {

        #if !clay_sdl_headless
        // A window that is not focusable is shown without taking the keyboard from the
        // window that has it
        SDL.showWindow(extra.window, extra.focusable);
        extra.hidden = false;
        syncAppVisibility();
        #end

    }

    /** Size in pixels and pixel density of a window opened with `createWindow`, from SDL. */
    function updateExtraWindowMetrics(extra:SDLExtraWindow):Void {

        SDL.getWindowSizeInPixels(extra.window, _sdlSize);
        extra.w = _sdlSize.w;
        extra.h = _sdlSize.h;
        var density:Float = SDL.getWindowPixelDensity(extra.window);
        extra.pixelDensity = density > 0 ? density : 1.0;

    }

    /** Like `windowDevicePixelRatio`, for any SDL window. */
    function sdlWindowDevicePixelRatio(sdlWindow:SDLWindowPointer):Float {

        #if clay_no_display_scale
        var scale:Float = SDL.getWindowPixelDensity(sdlWindow);
        #else
        var scale:Float = SDL.getWindowDisplayScale(sdlWindow);
        #end
        return scale > 0 ? scale : 1.0;

    }

    /** Like `windowDesktopScale`, for any SDL window. */
    function sdlWindowDesktopScale(sdlWindow:SDLWindowPointer):Float {

        #if clay_no_display_scale
        return 1.0;
        #else
        return windowCoordsArePixels ? sdlWindowDevicePixelRatio(sdlWindow) : 1.0;
        #end

    }

    /** Like `resizeWindowToLogicalSize`, for any SDL window. */
    function resizeSdlWindowToLogicalSize(sdlWindow:SDLWindowPointer, width:Int, height:Int):Bool {

        var scale = sdlWindowDevicePixelRatio(sdlWindow);
        var density:Float = SDL.getWindowPixelDensity(sdlWindow);
        if (density <= 0) {
            density = 1.0;
        }
        var targetWidth = Math.round(width * scale / density);
        var targetHeight = Math.round(height * scale / density);

        SDL.getWindowSize(sdlWindow, _sdlSize);
        if (_sdlSize.w != targetWidth || _sdlSize.h != targetHeight) {
            SDL.setDpiChangeHandlerBypass(true);
            SDL.setWindowSize(sdlWindow, targetWidth, targetHeight);
            SDL.syncWindow(sdlWindow);
            SDL.setDpiChangeHandlerBypass(false);
            return true;
        }

        return false;

    }

    function applyExtraWindowMinimumSize(extra:SDLExtraWindow):Void {

        // Logical units to window coordinates, like `applyWindowMinimumSize`
        var scale = sdlWindowDevicePixelRatio(extra.window);
        var density:Float = SDL.getWindowPixelDensity(extra.window);
        if (density <= 0) {
            density = 1.0;
        }
        SDL.setWindowMinimumSize(extra.window, Math.round(extra.minW * scale / density), Math.round(extra.minH * scale / density));

    }

    /** Like `applyWindowResizeBorder`, for a window opened with `createWindow`. */
    function applyExtraWindowResizeBorder(extra:SDLExtraWindow):Void {

        #if (windows || linux)
        SDL.setWindowResizeBorder(extra.window, extra.borderless && extra.resizable ? RESIZE_BORDER * sdlWindowDesktopScale(extra.window) : 0);
        #end

    }

    /** Like `applyWindowHitRegions`, for a window opened with `createWindow`. */
    function applyExtraWindowHitRegions(extra:SDLExtraWindow):Void {

        final scale = sdlWindowDesktopScale(extra.window);
        if (scale == 1.0) {
            SDL.setWindowHitRegions(extra.window, extra.hitRegions);
            return;
        }
        final regions = extra.hitRegions;
        final scaled:Array<Float> = [];
        var i = 0;
        while (i + 4 < regions.length) {
            scaled.push(regions[i] * scale);
            scaled.push(regions[i + 1] * scale);
            scaled.push(regions[i + 2] * scale);
            scaled.push(regions[i + 3] * scale);
            scaled.push(regions[i + 4]);
            i += 5;
        }
        SDL.setWindowHitRegions(extra.window, scaled);

    }

    /** Ratio from SDL window coordinates to pixels, for the window with this id. */
    function pixelDensityOf(windowId:Int):Float {

        if (windowId != mainSdlWindowId) {
            final extra = extraWindowOf(windowId);
            if (extra != null) return extra.pixelDensity;
        }
        return pixelDensity;

    }

    /**
     * Clay follows the visibility of the main window to slow the loop down, or put it to
     * sleep, while the app is not seen. With more windows the app is seen as long as one of
     * them is: clay is told whether another window than the main one is on screen. Called
     * after each window event of such a window, and when one is shown, hidden or closed.
     */
    function syncAppVisibility():Void {

        var otherVisible = false;
        for (i in 0...extraWindows.length) {
            final extra = extraWindows[i];
            if (!extra.hidden && !extra.minimized && !extra.occluded) {
                otherVisible = true;
                break;
            }
        }
        app.otherWindowVisible = otherVisible;
        final visible = otherVisible || (!app.windowHidden && !app.windowMinimized && !app.windowOccluded);
        if (visible != app.windowVisible) {
            app.windowVisible = visible;
            app.throttle.visibilityChanged(visible);
        }

    }

    /**
     * A window event of a window opened with `createWindow`: it updates what is kept for
     * that window, never what is kept for the main one, and is given to the app with the
     * id of its window.
     */
    function handleExtraWindowEvent(extra:SDLExtraWindow, e:SDLEvent):Void {

        var data1 = e.windowData1;
        var data2 = e.windowData2;
        final timestamp = e.timestamp.toInt() / 1000.0;

        var type:WindowEventType = UNKNOWN;
        switch e.type {

            case SDL.SDL_EVENT_WINDOW_SHOWN:
                type = SHOWN;
                extra.hidden = false;
                #if mac
                // SDL shows the window again with its parent: AppKit then gives it the
                // level of the parent
                if (extra.alwaysOnTop) SDL.refreshWindowLevel(extra.window);
                #end

            case SDL.SDL_EVENT_WINDOW_HIDDEN:
                type = HIDDEN;
                extra.hidden = true;

            case SDL.SDL_EVENT_WINDOW_EXPOSED:
                type = EXPOSED;
                extra.occluded = false;

            case SDL.SDL_EVENT_WINDOW_OCCLUDED:
                type = OCCLUDED;
                extra.occluded = true;

            case SDL.SDL_EVENT_WINDOW_MOVED:
                type = MOVED;
                extra.posX = data1;
                extra.posY = data2;

            case SDL.SDL_EVENT_WINDOW_MINIMIZED:
                type = MINIMIZED;
                extra.minimized = true;

            case SDL.SDL_EVENT_WINDOW_MAXIMIZED:
                type = MAXIMIZED;
                checkExtraWindowFullscreenState(extra, timestamp);

            case SDL.SDL_EVENT_WINDOW_RESTORED:
                type = RESTORED;
                extra.minimized = false;
                checkExtraWindowFullscreenState(extra, timestamp);

            case SDL.SDL_EVENT_WINDOW_ENTER_FULLSCREEN | SDL.SDL_EVENT_WINDOW_LEAVE_FULLSCREEN:
                checkExtraWindowFullscreenState(extra, timestamp);

            case SDL.SDL_EVENT_WINDOW_MOUSE_ENTER:
                type = ENTER;

            case SDL.SDL_EVENT_WINDOW_MOUSE_LEAVE:
                type = LEAVE;

            case SDL.SDL_EVENT_WINDOW_FOCUS_GAINED:
                type = FOCUS_GAINED;
                extra.focused = true;
                extra.focusOrder = ++focusCounter;
                // A window that gets the focus is on screen
                extra.occluded = false;

            case SDL.SDL_EVENT_WINDOW_FOCUS_LOST:
                type = FOCUS_LOST;
                extra.focused = false;

            case SDL.SDL_EVENT_WINDOW_CLOSE_REQUESTED:
                // Only told to the app, which closes the window (`destroyWindow`) or not
                type = CLOSE;

            case SDL.SDL_EVENT_WINDOW_RESIZED:
                type = RESIZED;
                // Event data is in window coordinates, use the actual size in pixels instead
                updateExtraWindowMetrics(extra);
                data1 = extra.w;
                data2 = extra.h;

            case SDL.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
                type = SIZE_CHANGED;
                updateExtraWindowMetrics(extra);
                data1 = extra.w;
                data2 = extra.h;

            case SDL.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED:
                updateExtraWindowMetrics(extra);
                if (windowCoordsArePixels) {
                    // The minimum size, the hit regions and the resize edges are kept in logical units
                    if (extra.minW > 0 || extra.minH > 0) applyExtraWindowMinimumSize(extra);
                    if (extra.hitRegions.length > 0) applyExtraWindowHitRegions(extra);
                    applyExtraWindowResizeBorder(extra);
                }

            case _:

        }

        #if (mac && gles_angle)
        final sdlType:Int = e.type;
        if (sdlType != SDL.SDL_EVENT_WINDOW_MOVED
            && sdlType != SDL.SDL_EVENT_WINDOW_MOUSE_ENTER
            && sdlType != SDL.SDL_EVENT_WINDOW_MOUSE_LEAVE
            && sdlType != SDL.SDL_EVENT_WINDOW_HIT_TEST) {
            // The Metal layer may be created again when the window changes
            extra.maxDrawablesDirty = true;
        }
        #end

        if (type != UNKNOWN) {
            emitExtraWindowEvent(type, timestamp, extra.id, data1, data2);
        }

    }

    /**
     * Gives a window event of another window than the main one to the app. Not through
     * `Clay.emitWindowEvent`: what it keeps (hidden, minimized, occluded, the audio
     * suspended while minimized) is about the main window. The focus is the one of the
     * app, whichever window has it: SDL tells the window that loses it before the one that
     * gets it, so the last event says whether the app has it.
     */
    function emitExtraWindowEvent(type:WindowEventType, timestamp:Float, windowId:Int, x:Int, y:Int):Void {

        switch type {
            case FOCUS_GAINED:
                app.throttle.focusChanged(true);
                app.windowInBackground = false;
            case FOCUS_LOST:
                app.throttle.focusChanged(false);
                app.windowInBackground = true;
            case _:
        }
        app.throttle.markActive();
        app.events.windowEvent(type, timestamp, windowId, x, y);

    }

    function checkExtraWindowFullscreenState(extra:SDLExtraWindow, timestamp:Float):Void {

        #if mac
        var isFullscreen = SDL.isWindowInFullscreenSpace(extra.window) || extra.sdlFullscreen;
        #else
        var isFullscreen = extra.sdlFullscreen;
        #end

        if (isFullscreen != extra.fullscreen) {
            extra.fullscreen = isFullscreen;
            emitExtraWindowEvent(isFullscreen ? ENTER_FULLSCREEN : EXIT_FULLSCREEN, timestamp, extra.id, 0, 0);
        }

    }

/// More windows than the main one: the functions that take the id of a window

    override public function windowWidthOf(windowId:Int):Int {

        final extra = extraWindowOf(windowId);
        return extra != null ? extra.w : windowW;

    }

    override public function windowHeightOf(windowId:Int):Int {

        final extra = extraWindowOf(windowId);
        return extra != null ? extra.h : windowH;

    }

    override public function windowDevicePixelRatioOf(windowId:Int):Float {

        final extra = extraWindowOf(windowId);
        return extra != null ? sdlWindowDevicePixelRatio(extra.window) : windowDevicePixelRatio();

    }

    override public function windowDesktopScaleOf(windowId:Int):Float {

        final extra = extraWindowOf(windowId);
        return extra != null ? sdlWindowDesktopScale(extra.window) : windowDesktopScale();

    }

    override public function windowPositionOf(windowId:Int, result:Array<Int>):Bool {

        while (result.length < 2) result.push(0);
        final extra = extraWindowOf(windowId);
        if (extra != null) {
            result[0] = extra.posX;
            result[1] = extra.posY;
            return true;
        }
        if (windowId != mainSdlWindowId || window == null) return false;
        result[0] = windowPosX;
        result[1] = windowPosY;
        return true;

    }

    override public function setWindowPositionOf(windowId:Int, x:Int, y:Int):Bool {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            return windowId == mainSdlWindowId ? setWindowPosition(x, y) : false;
        }
        if (extra.fullscreen) return false;
        final result = SDL.setWindowPosition(extra.window, x, y);
        if (result) {
            SDL.syncWindow(extra.window);
            SDL.getWindowPosition(extra.window, _sdlPoint);
            extra.posX = _sdlPoint.x;
            extra.posY = _sdlPoint.y;
        }
        return result;

    }

    override public function setWindowSizeOf(windowId:Int, width:Int, height:Int):Bool {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            return windowId == mainSdlWindowId ? setWindowSize(width, height) : false;
        }
        if (width <= 0 || height <= 0 || extra.fullscreen) return false;

        final prevW = extra.w;
        final prevH = extra.h;
        if (SDL.isWindowMaximized(extra.window)) {
            // A maximized window ignores size requests: restore it first
            SDL.restoreWindow(extra.window);
            SDL.syncWindow(extra.window);
        }
        resizeSdlWindowToLogicalSize(extra.window, width, height);
        updateExtraWindowMetrics(extra);
        return extra.w != prevW || extra.h != prevH;

    }

    override public function setWindowMinimumSizeOf(windowId:Int, width:Int, height:Int):Void {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            if (windowId == mainSdlWindowId) setWindowMinimumSize(width, height);
            return;
        }
        extra.minW = width > 0 ? width : 0;
        extra.minH = height > 0 ? height : 0;
        applyExtraWindowMinimumSize(extra);

    }

    override public function setWindowTitleOf(windowId:Int, title:String):Void {

        final extra = extraWindowOf(windowId);
        if (extra != null) {
            SDL.setWindowTitle(extra.window, title);
        }
        else if (windowId == mainSdlWindowId) {
            setWindowTitle(title);
        }

    }

    /**
     * Shows a window. The main window: as `showWindow` (it does something for a window
     * created hidden only, as before).
     */
    override public function showWindowOf(windowId:Int):Void {

        final extra = extraWindowOf(windowId);
        if (extra != null) {
            showExtraWindow(extra);
        }
        else if (windowId == mainSdlWindowId) {
            showWindow();
        }

    }

    /**
     * Hides a window. The main window is then as a window created hidden
     * (`config.window.startsHidden`): `showWindowOf`, `showWindow` or
     * `showWindowAfterNextFrame` show it again.
     */
    override public function hideWindowOf(windowId:Int):Void {

        final extra = extraWindowOf(windowId);
        if (extra != null) {
            SDL.hideWindow(extra.window);
            extra.hidden = true;
            syncAppVisibility();
        }
        else if (windowId == mainSdlWindowId && window != null && !windowHidden) {
            showWindowAfterFrame = false;
            windowHidden = true;
            SDL.hideWindow(window);
        }

    }

    override public function isWindowVisibleOf(windowId:Int):Bool {

        final sdlWindow = sdlWindowOf(windowId);
        if (sdlWindow == null) return false;
        return (SDL.windowState(sdlWindow) & (SDL.WINDOW_STATE_HIDDEN | SDL.WINDOW_STATE_MINIMIZED)) == 0;

    }

    override public function minimizeWindowOf(windowId:Int):Void {

        final sdlWindow = sdlWindowOf(windowId);
        if (sdlWindow != null) SDL.minimizeWindow(sdlWindow);

    }

    override public function maximizeWindowOf(windowId:Int):Void {

        final sdlWindow = sdlWindowOf(windowId);
        if (sdlWindow != null) SDL.maximizeWindow(sdlWindow);

    }

    override public function restoreWindowOf(windowId:Int):Void {

        final sdlWindow = sdlWindowOf(windowId);
        if (sdlWindow != null) SDL.restoreWindow(sdlWindow);

    }

    override public function isWindowMaximizedOf(windowId:Int):Bool {

        final sdlWindow = sdlWindowOf(windowId);
        return sdlWindow != null && SDL.isWindowMaximized(sdlWindow);

    }

    override public function isWindowMinimizedOf(windowId:Int):Bool {

        final sdlWindow = sdlWindowOf(windowId);
        return sdlWindow != null && (SDL.windowState(sdlWindow) & SDL.WINDOW_STATE_MINIMIZED) != 0;

    }

    override public function isWindowFocusedOf(windowId:Int):Bool {

        final extra = extraWindowOf(windowId);
        if (extra != null) return extra.focused;
        return windowId == mainSdlWindowId && windowFocused;

    }

    override public function activateWindowOf(windowId:Int):Void {

        final extra = extraWindowOf(windowId);
        if (extra != null) {
            #if !clay_sdl_headless
            SDL.raiseWindow(extra.window);
            #end
        }
        else if (windowId == mainSdlWindowId) {
            activateWindow();
        }

    }

    override public function setWindowFullscreenOf(windowId:Int, fullscreen:Bool):Bool {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            return windowId == mainSdlWindowId ? setWindowFullscreen(fullscreen) : false;
        }

        #if mac
        if (SDL.isWindowInFullscreenSpace(extra.window) && !extra.sdlFullscreen) {
            // Already in the fullscreen of a space, like the main window
            return fullscreen;
        }
        #end
        if (extra.fullscreen == fullscreen) {
            return true;
        }
        extra.sdlFullscreen = fullscreen;
        extra.fullscreen = fullscreen;

        // Let SDL restore/resize the window itself, even if DPI changes in the process
        SDL.setDpiChangeHandlerBypass(true);
        final result = SDL.setWindowFullscreen(extra.window, fullscreen);
        SDL.setDpiChangeHandlerBypass(false);
        return result;

    }

    override public function setWindowBorderlessOf(windowId:Int, borderless:Bool):Void {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            if (windowId == mainSdlWindowId) setWindowBorderless(borderless);
            return;
        }
        extra.borderless = borderless;
        SDL.setWindowBordered(extra.window, !borderless);
        #if windows
        if (extra.borderlessShadow) {
            // A window with the border of the system keeps its frame as it is
            SDL.setWindowBorderlessShadow(extra.window, borderless);
        }
        #end
        applyExtraWindowResizeBorder(extra);
        #if mac
        if (!borderless && extra.titleBarStyle != 0) {
            // The title bar is created again by AppKit: style it again
            SDL.setWindowTitleBarStyle(extra.window, extra.titleBarStyle, extra.titleBarButtonsX, extra.titleBarButtonsY);
        }
        #end

    }

    override public function setWindowTitleBarStyleOf(windowId:Int, style:Int, buttonsX:Float, buttonsY:Float):Void {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            if (windowId == mainSdlWindowId) setWindowTitleBarStyle(style, buttonsX, buttonsY);
            return;
        }
        extra.titleBarStyle = style;
        extra.titleBarButtonsX = buttonsX;
        extra.titleBarButtonsY = buttonsY;
        #if mac
        SDL.setWindowTitleBarStyle(extra.window, style, buttonsX, buttonsY);
        #end

    }

    override public function setWindowHitRegionsOf(windowId:Int, regions:Array<Float>):Void {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            if (windowId == mainSdlWindowId) setWindowHitRegions(regions);
            return;
        }
        extra.hitRegions = regions != null ? regions.copy() : [];
        applyExtraWindowHitRegions(extra);

    }

    override public function showWindowMenuOf(windowId:Int, x:Float, y:Float):Void {

        final extra = extraWindowOf(windowId);
        if (extra == null) {
            if (windowId == mainSdlWindowId) showWindowMenu(x, y);
            return;
        }
        final scale = sdlWindowDesktopScale(extra.window);
        SDL.showWindowSystemMenu(extra.window, Std.int(x * scale), Std.int(y * scale));

    }

    override public function windowDisplayUsableBoundsOf(windowId:Int, result:Array<Int>):Bool {

        final sdlWindow = sdlWindowOf(windowId);
        if (sdlWindow == null) return false;
        while (result.length < 4) result.push(0);
        return SDL.getWindowDisplayUsableBounds(sdlWindow, result);

    }

    /** Wayland tells an app neither where the pointer is on the desktop nor where its windows are. */
    var waylandChecked:Bool = false;

    var wayland:Bool = false;

    function isWayland():Bool {

        if (!waylandChecked) {
            waylandChecked = true;
            wayland = SDL.getCurrentVideoDriver() == 'wayland';
        }
        return wayland;

    }

    override public function globalMousePosition(result:Array<Float>):Bool {

        if (isWayland()) return false;
        while (result.length < 2) result.push(0);
        SDL.getGlobalMouseState(result);
        return true;

    }

    override public function captureMouse(enabled:Bool):Bool {

        return SDL.captureMouse(enabled);

    }

    /**
     * The window of the app in front at a point of the desktop. A tool window that cannot
     * take the focus (the image that follows a drag) is never the answer: what is under it
     * is. SDL does not know which window is in front: the system is asked where it can
     * tell (macOS, Windows); elsewhere (X11) the windows that got the focus last are taken
     * to be in front, the ones that stay on top first.
     */
    override public function windowIdAtGlobalPoint(x:Float, y:Float):Int {

        if (window == null || isWayland()) return -1;

        final candidates = windowIdCandidates;
        candidates.resize(0);
        candidates.push(mainSdlWindowId);
        for (i in 0...extraWindows.length) {
            final extra = extraWindows[i];
            if (extra.utility && !extra.focusable) continue;
            candidates.push(extra.id);
        }

        final native = SDL.windowIdAtGlobalPoint(x, y, candidates);
        if (native > 0) return native;
        if (native == 0) return -1;

        // The system does not tell: from the order the windows got the focus in
        var best = -1;
        var bestOnTop = false;
        var bestOrder = -1;
        for (i in 0...candidates.length) {
            final id = candidates[i];
            final extra = id != mainSdlWindowId ? extraWindowOf(id) : null;
            final sdlWindow = extra != null ? extra.window : window;
            if ((SDL.windowState(sdlWindow) & (SDL.WINDOW_STATE_HIDDEN | SDL.WINDOW_STATE_MINIMIZED)) != 0) continue;
            SDL.getWindowPosition(sdlWindow, _sdlPoint);
            SDL.getWindowSize(sdlWindow, _sdlSize);
            if (x < _sdlPoint.x || y < _sdlPoint.y || x >= _sdlPoint.x + _sdlSize.w || y >= _sdlPoint.y + _sdlSize.h) continue;
            final onTop = extra != null && extra.alwaysOnTop;
            final order = extra != null ? extra.focusOrder : mainFocusOrder;
            if (best == -1 || (onTop && !bestOnTop) || (onTop == bestOnTop && order > bestOrder)) {
                best = id;
                bestOnTop = onTop;
                bestOrder = order;
            }
        }
        return best;

    }

    override public function displays(result:Array<Float>):Int {

        result.resize(0);
        return SDL.getDisplays(result);

    }

    #end

/// Input

    function handleInputEvent(e:SDLEvent) {

        switch e.type {

        /// Keys

            case SDL.SDL_EVENT_KEY_DOWN:
                if (!skipKeyboardEvents) {
                    app.input.emitKeyDown(
                        e.keycode,
                        e.keyScancode,
                        e.keyRepeat,
                        toKeyMod(e.keymod),
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                    #if (mac && !ios)
                    if (menuBarInstalled) {
                        // The menu bar left this shortcut to the app
                        final menuItemId = SDL.takeMenuKeyEquivalent(_sdlEvent);
                        if (menuItemId != -1) {
                            app.events.menuKeyEquivalent(menuItemId);
                        }
                    }
                    #end
                }

            case SDL.SDL_EVENT_KEY_UP:
                if (!skipKeyboardEvents) {
                    app.input.emitKeyUp(
                        e.keycode,
                        e.keyScancode,
                        e.keyRepeat,
                        toKeyMod(e.keymod),
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                }

            case SDL.SDL_EVENT_TEXT_EDITING:
                if (!skipKeyboardEvents) {
                    app.input.emitText(
                        e.editText,
                        e.editStart,
                        e.editLength,
                        TextEventType.EDIT,
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                }

            case SDL.SDL_EVENT_TEXT_INPUT:
                if (!skipKeyboardEvents) {
                    app.input.emitText(
                        e.textText,
                        0,
                        0,
                        TextEventType.INPUT,
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                }

        /// Mouse

            case SDL.SDL_EVENT_MOUSE_MOTION:
                if (!skipMouseEvents) {
                    app.input.emitMouseMove(
                        eventToPixels(e, e.motionX),
                        eventToPixels(e, e.motionY),
                        eventToPixels(e, e.motionXrel),
                        eventToPixels(e, e.motionYrel),
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                }

            case SDL.SDL_EVENT_MOUSE_BUTTON_DOWN:
                if (!skipMouseEvents) {
                    app.input.emitMouseDown(
                        eventToPixels(e, e.mouseX),
                        eventToPixels(e, e.mouseY),
                        e.mouseButton - 1,
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                }
            case SDL.SDL_EVENT_MOUSE_BUTTON_UP:
                if (!skipMouseEvents) {
                    app.input.emitMouseUp(
                        eventToPixels(e, e.mouseX),
                        eventToPixels(e, e.mouseY),
                        e.mouseButton - 1,
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                }

            case SDL.SDL_EVENT_MOUSE_WHEEL:
                #if (mac && !ios)
                // The phase recorded for this event (taken even when mouse
                // events are skipped, to stay in step with the events)
                final scrollPhase = SDL.takeScrollPhase(e.wheelX, e.wheelY);
                emitLoneScrollPhases();
                #else
                final scrollPhase = 0;
                #end
                if (!skipMouseEvents) {
                    // Raw scroll deltas, positive when the content moves up or left
                    // (SDL's y is positive away from the user). On macOS SDL
                    // reports a precise device (trackpad, smooth scrolling) as
                    // points times 0.1, almost always fractional, and a notched
                    // wheel as whole lines: whole values are taken as lines,
                    // the others as pixels once the 0.1 is undone. Elsewhere
                    // SDL reports lines (fractional on high resolution wheels).
                    #if mac
                    // A precise gesture can still produce a whole value now
                    // and then: once a fractional value was seen, the events
                    // of the next 0.5 s stay pixels
                    final now = haxe.Timer.stamp();
                    final whole = e.wheelX == Math.round(e.wheelX) && e.wheelY == Math.round(e.wheelY);
                    if (!whole) {
                        lastPreciseScrollTime = now;
                    }
                    if (whole && now - lastPreciseScrollTime > 0.5) {
                        app.input.emitMouseScroll(e.wheelX, -e.wheelY, 1, e.timestamp.toInt() / 1000.0, Std.int(e.windowID), scrollPhase);
                    }
                    else if (resampleWheel(e, scrollPhase)) {
                        // Comes out on the beat of the frames (see sampleWheel())
                        return;
                    }
                    else {
                        app.input.emitMouseScroll(e.wheelX * 10.0, -e.wheelY * 10.0, 0, e.timestamp.toInt() / 1000.0, Std.int(e.windowID), scrollPhase);
                    }
                    #else
                    app.input.emitMouseScroll(e.wheelX, -e.wheelY, 1, e.timestamp.toInt() / 1000.0, Std.int(e.windowID));
                    #end

                    final wheelFactor = -5.0; // Try to have consistent behavior between web and native platforms
                    app.input.emitMouseWheel(
                        #if !clay_no_wheel_round
                        Math.round(e.wheelX * wheelFactor),
                        Math.round(e.wheelY * wheelFactor),
                        #else
                        e.wheelX * wheelFactor,
                        e.wheelY * wheelFactor,
                        #end
                        e.timestamp.toInt() / 1000.0,
                        Std.int(e.windowID)
                    );
                }

        /// Touch

            case SDL.SDL_EVENT_FINGER_DOWN:
                app.input.emitTouchDown(
                    e.tfingerX,
                    e.tfingerY,
                    e.tfingerDx,
                    e.tfingerDy,
                    toFingerId(e.tfingerId.toInt()),
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_FINGER_UP:
                app.input.emitTouchUp(
                    e.tfingerX,
                    e.tfingerY,
                    e.tfingerDx,
                    e.tfingerDy,
                    toFingerId(e.tfingerId.toInt()),
                    e.timestamp.toInt() / 1000.0
                );
                removeFingerId(e.tfingerId.toInt());

            case SDL.SDL_EVENT_FINGER_MOTION:
                app.input.emitTouchMove(
                    e.tfingerX,
                    e.tfingerY,
                    e.tfingerDx,
                    e.tfingerDy,
                    toFingerId(e.tfingerId.toInt()),
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_FINGER_CANCELED:
                app.input.emitTouchCancel(
                    e.tfingerX,
                    e.tfingerY,
                    e.tfingerDx,
                    e.tfingerDy,
                    toFingerId(e.tfingerId.toInt()),
                    e.timestamp.toInt() / 1000.0
                );
                removeFingerId(e.tfingerId.toInt());

        #if clay_sdl_joystick_to_gamepad

        /// Joystick events

            case SDL.SDL_EVENT_JOYSTICK_AXIS_MOTION:

                if (!SDL.isGamepad(e.jaxisWhich)) {
                    // (range: -32768 to 32767)
                    var val:Float = (e.jaxisValue+32768)/(32767+32768);
                    var normalizedVal = (-0.5 + val) * 2.0;

                    app.input.emitGamepadAxis(
                        e.jaxisWhich,
                        e.jaxisAxis,
                        normalizedVal,
                        e.timestamp.toInt() / 1000.0
                    );
                }

            case SDL.SDL_EVENT_JOYSTICK_BUTTON_DOWN:

                if (!SDL.isGamepad(e.jbuttonWhich)) {
                    app.input.emitGamepadDown(
                        e.jbuttonWhich,
                        e.jbuttonButton,
                        1,
                        e.timestamp.toInt() / 1000.0
                    );
                }

            case SDL.SDL_EVENT_JOYSTICK_BUTTON_UP:

                if (!SDL.isGamepad(e.jbuttonWhich)) {
                    app.input.emitGamepadUp(
                        e.jbuttonWhich,
                        e.jbuttonButton,
                        0,
                        e.timestamp.toInt() / 1000.0
                    );
                }

            case SDL.SDL_EVENT_JOYSTICK_ADDED:

                if (!SDL.isGamepad(e.jdeviceWhich)) {
                    var joystick = SDL.openJoystick(e.jdeviceWhich);
                    joysticks.set(e.jdeviceWhich, joystick);

                    app.input.emitGamepadDevice(
                        e.jdeviceWhich,
                        SDL.getJoystickNameForID(e.jdeviceWhich),
                        GamepadDeviceEventType.DEVICE_ADDED,
                        e.timestamp.toInt() / 1000.0
                    );
                }

            case SDL.SDL_EVENT_JOYSTICK_REMOVED:

                if (!SDL.isGamepad(e.jdeviceWhich)) {
                    var joystick = joysticks.get(e.jdeviceWhich);
                    SDL.closeJoystick(joystick);
                    joysticks.remove(e.jdeviceWhich);

                    app.input.emitGamepadDevice(
                        e.jdeviceWhich,
                        SDL.getJoystickNameForID(e.jdeviceWhich),
                        GamepadDeviceEventType.DEVICE_REMOVED,
                        e.timestamp.toInt() / 1000.0
                    );
                }

        #end

        /// Gamepad

            case SDL.SDL_EVENT_GAMEPAD_AXIS_MOTION:
                // (range: -32768 to 32767)
                var val:Float = (e.gaxisValue+32768)/(32767+32768);
                var normalizedVal = (-0.5 + val) * 2.0;
                app.input.emitGamepadAxis(
                    e.gaxisWhich,
                    e.gaxisAxis,
                    normalizedVal,
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_GAMEPAD_BUTTON_DOWN:
                app.input.emitGamepadDown(
                    e.gbuttonWhich,
                    e.gbuttonButton,
                    1,
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_GAMEPAD_BUTTON_UP:
                app.input.emitGamepadUp(
                    e.gbuttonWhich,
                    e.gbuttonButton,
                    0,
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_GAMEPAD_ADDED:

                var _gamepad = SDL.openGamepad(e.gdeviceWhich);
                var instanceId = SDL.getJoystickID(cast _gamepad.raw);
                gamepads.set(e.gdeviceWhich, _gamepad);
                gamepadInstanceIds.set(instanceId, e.gdeviceWhich);

                #if !clay_no_gamepad_sensor
                SDL.setGamepadSensorEnabled(_gamepad, SDL.SDL_SENSOR_GYRO, true);
                #end

                app.input.emitGamepadDevice(
                    instanceId,
                    SDL.getGamepadNameForID(e.gdeviceWhich),
                    GamepadDeviceEventType.DEVICE_ADDED,
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_GAMEPAD_REMOVED:

                var _gamepad = gamepads.get(e.gdeviceWhich);
                SDL.closeGamepad(_gamepad);
                gamepads.remove(e.gdeviceWhich);

                var deviceIndex = gamepadInstanceIds.exists(e.gdeviceWhich) ? gamepadInstanceIds.get(e.gdeviceWhich) : e.gdeviceWhich;

                app.input.emitGamepadDevice(
                    e.gdeviceWhich,
                    SDL.getGamepadNameForID(deviceIndex),
                    GamepadDeviceEventType.DEVICE_REMOVED,
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_GAMEPAD_REMAPPED:

                var deviceIndex = gamepadInstanceIds.exists(e.gdeviceWhich) ? gamepadInstanceIds.get(e.gdeviceWhich) : e.gdeviceWhich;

                app.input.emitGamepadDevice(
                    e.gdeviceWhich,
                    SDL.getGamepadNameForID(deviceIndex),
                    GamepadDeviceEventType.DEVICE_REMAPPED,
                    e.timestamp.toInt() / 1000.0
                );

            case SDL.SDL_EVENT_GAMEPAD_SENSOR_UPDATE:
                if (e.gsensorSensor == SDL.SDL_SENSOR_GYRO) {
                    var data = e.gsensorData;
                    app.input.emitGamepadGyro(
                        e.gsensorWhich,
                        data[0], data[1], data[2],
                        e.timestamp.toInt() / 1000.0
                    );
                }

            case _:

        }

    }

    function toFingerId(value:Int64):Int {

        if (!fingerIdList.exists(value)) {
            fingerIdList.set(value, nextFingerId);
            nextFingerId++;
            if (nextFingerId > 999999999)
                nextFingerId = 1;
        }
        return fingerIdList.get(value);

    }

    function removeFingerId(value:Int64):Void {

        if (fingerIdList.exists(value)) {
            fingerIdList.remove(value);
        }

    }

    inline function toPixels(value:Float):Int {
        return Math.floor(pixelDensity * value);
    }

    /** A mouse coordinate of an event, in pixels of the window the event is for. */
    inline function eventToPixels(e:SDLEvent, value:Float):Int {
        #if ((mac || windows || linux) && !(ios || tvos || android))
        return extraWindows.length == 0 ? toPixels(value) : Math.floor(pixelDensityOf(Std.int(e.windowID)) * value);
        #else
        return toPixels(value);
        #end
    }

    /** Helper to return a `ModState` (shift, ctrl etc) from a given `InputEvent` */
    function toKeyMod(modValue:Int):ModState {

        var input = app.input;

        // modValue is a bit mask: several modifiers (and locks) can be active at once
        input.modState.none    = (modValue == SDL.SDL_KMOD_NONE);
        input.modState.lshift  = (modValue & SDL.SDL_KMOD_LSHIFT) != 0;
        input.modState.rshift  = (modValue & SDL.SDL_KMOD_RSHIFT) != 0;
        input.modState.lctrl   = (modValue & SDL.SDL_KMOD_LCTRL) != 0;
        input.modState.rctrl   = (modValue & SDL.SDL_KMOD_RCTRL) != 0;
        input.modState.lalt    = (modValue & SDL.SDL_KMOD_LALT) != 0;
        input.modState.ralt    = (modValue & SDL.SDL_KMOD_RALT) != 0;
        input.modState.lmeta   = (modValue & SDL.SDL_KMOD_LGUI) != 0;
        input.modState.rmeta   = (modValue & SDL.SDL_KMOD_RGUI) != 0;
        input.modState.num     = (modValue & SDL.SDL_KMOD_NUM) != 0;
        input.modState.caps    = (modValue & SDL.SDL_KMOD_CAPS) != 0;
        input.modState.mode    = (modValue & SDL.SDL_KMOD_MODE) != 0;
        input.modState.ctrl    = (modValue & SDL.SDL_KMOD_CTRL) != 0;
        input.modState.shift   = (modValue & SDL.SDL_KMOD_SHIFT) != 0;
        input.modState.alt     = (modValue & SDL.SDL_KMOD_ALT) != 0;
        input.modState.meta    = (modValue & SDL.SDL_KMOD_GUI) != 0;

        return app.input.modState;

    }

/// Window

    /** `SDL_EVENT_DISPLAY_FIRST` */
    static inline var SDL_EVENT_DISPLAY_FIRST:Int = 0x151;
    /** `SDL_EVENT_DISPLAY_LAST` */
    static inline var SDL_EVENT_DISPLAY_LAST:Int = 0x158;
    /** `SDL_EVENT_WINDOW_FIRST` */
    static inline var SDL_EVENT_WINDOW_FIRST:Int = 0x202;
    /** `SDL_EVENT_WINDOW_LAST` */
    static inline var SDL_EVENT_WINDOW_LAST:Int = 0x21A;

    function handleWindowEvent(e:SDLEvent) {

        #if ((mac || windows || linux) && !(ios || tvos || android))
        if (multiWindowUsed) {
            final windowEventType:Int = e.type;
            if (windowEventType >= SDL_EVENT_WINDOW_FIRST && windowEventType <= SDL_EVENT_WINDOW_LAST) {
                final eventWindowId:Int = Std.int(e.windowID);
                if (eventWindowId != mainSdlWindowId) {
                    // An event of another window: what is below is about the main window
                    // only. A window that was destroyed has events left in the queue
                    // (hidden, focus lost, destroyed): nobody is told about them
                    final extra = extraWindowOf(eventWindowId);
                    if (extra != null) {
                        handleExtraWindowEvent(extra, e);
                        syncAppVisibility();
                    }
                    return;
                }
                if (windowEventType == SDL.SDL_EVENT_WINDOW_FOCUS_GAINED) {
                    mainFocusOrder = ++focusCounter;
                }
            }
        }
        #end

        var data1 = e.windowData1;
        var data2 = e.windowData2;

        #if (mac && !ios)
        if (debugResize) {
            final eventType:Int = e.type;
            if (eventType >= SDL_EVENT_WINDOW_FIRST && eventType <= SDL_EVENT_WINDOW_LAST
                && eventType != SDL.SDL_EVENT_WINDOW_MOUSE_ENTER && eventType != SDL.SDL_EVENT_WINDOW_MOUSE_LEAVE
                && eventType != SDL.SDL_EVENT_WINDOW_HIT_TEST) {
                debugResizeUntil = Timestamp.now() + 1.5;
                debugResizeLog(windowEventName(eventType) + ' ' + data1 + ',' + data2);
            }
        }
        #end

        var type:WindowEventType = UNKNOWN;
        switch e.type {

            case SDL.SDL_EVENT_WINDOW_SHOWN:
                type = SHOWN;

            case SDL.SDL_EVENT_WINDOW_HIDDEN:
                type = HIDDEN;

            case SDL.SDL_EVENT_WINDOW_EXPOSED:
                type = EXPOSED;

            case SDL.SDL_EVENT_WINDOW_OCCLUDED:
                type = OCCLUDED;

            case SDL.SDL_EVENT_WINDOW_MOVED:
                type = MOVED;
                windowPosX = data1;
                windowPosY = data2;

            case SDL.SDL_EVENT_WINDOW_MINIMIZED:
                type = MINIMIZED;

            case SDL.SDL_EVENT_WINDOW_MAXIMIZED:
                type = MAXIMIZED;
                checkFullscreenState(e);

            case SDL.SDL_EVENT_WINDOW_RESTORED:
                type = RESTORED;
                checkFullscreenState(e);

            case SDL.SDL_EVENT_WINDOW_ENTER_FULLSCREEN | SDL.SDL_EVENT_WINDOW_LEAVE_FULLSCREEN:
                // The fullscreen of a space (the green button, ctrl-cmd-f)
                // comes with these only: without them the app was never told
                checkFullscreenState(e);

            case SDL.SDL_EVENT_WINDOW_MOUSE_ENTER:
                type = ENTER;

            case SDL.SDL_EVENT_WINDOW_MOUSE_LEAVE:
                type = LEAVE;

            case SDL.SDL_EVENT_WINDOW_FOCUS_GAINED:
                type = FOCUS_GAINED;
                windowFocused = true;

            case SDL.SDL_EVENT_WINDOW_FOCUS_LOST:
                type = FOCUS_LOST;
                windowFocused = false;

            case SDL.SDL_EVENT_WINDOW_CLOSE_REQUESTED:
                type = CLOSE;

            case SDL.SDL_EVENT_WINDOW_RESIZED:
                type = RESIZED;
                // Event data is in window coordinates, use the actual size in pixels instead
                updateWindowMetrics();
                data1 = windowW;
                data2 = windowH;

            case SDL.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED:
                type = SIZE_CHANGED;
                updateWindowMetrics();
                data1 = windowW;
                data2 = windowH;

            case SDL.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED:
                // Density change is picked up by the screen update of the next tick
                updateWindowMetrics();
                if (windowCoordsArePixels && (windowMinW > 0 || windowMinH > 0)) {
                    // The minimum size is kept in logical units
                    applyWindowMinimumSize();
                }
                if (windowCoordsArePixels) {
                    // The hit regions and the resize edges are kept in logical units
                    if (windowHitRegions.length > 0) applyWindowHitRegions();
                    applyWindowResizeBorder();
                }

            case SDL.SDL_EVENT_WINDOW_DISPLAY_CHANGED:
                // Another display: its refresh rate may differ
                displayPeriodDirty = true;

            case _:

        }

        var sdlType:Int = e.type;
        if (sdlType >= SDL_EVENT_DISPLAY_FIRST && sdlType <= SDL_EVENT_DISPLAY_LAST) {
            // A display was added, removed or changed mode
            displayPeriodDirty = true;
        }

        #if ((mac || ios || tvos) && gles_angle)
        if (sdlType >= SDL_EVENT_WINDOW_FIRST && sdlType <= SDL_EVENT_WINDOW_LAST
            && sdlType != SDL.SDL_EVENT_WINDOW_MOVED
            && sdlType != SDL.SDL_EVENT_WINDOW_MOUSE_ENTER
            && sdlType != SDL.SDL_EVENT_WINDOW_MOUSE_LEAVE
            && sdlType != SDL.SDL_EVENT_WINDOW_HIT_TEST) {
            // The Metal layer may be created again when the window changes
            // (size, display, fullscreen): its drawable count is set again
            maxDrawablesDirty = true;
        }
        #end

        if (type != UNKNOWN) {
            app.emitWindowEvent(type, e.timestamp.toInt() / 1000.0, Std.int(e.windowID), data1, data2);
        }

    }

    function checkFullscreenState(e:SDLEvent):Void {

        #if mac
        var fullscreenSpace = SDL.isWindowInFullscreenSpace(window);
        #else
        var fullscreenSpace = false;
        #end

        var isFullscreen = fullscreenSpace || isSdlFullscreen;
        if (isFullscreen != app.config.window.fullscreen) {
            app.config.window.fullscreen = isFullscreen;

            if (isFullscreen) {
                app.emitWindowEvent(ENTER_FULLSCREEN, e.timestamp.toInt() / 1000.0, Std.int(e.windowID), 0, 0);
            } else {
                app.emitWindowEvent(EXIT_FULLSCREEN, e.timestamp.toInt() / 1000.0, Std.int(e.windowID), 0, 0);
            }
        }

    }

/// Live resize

    #if !(android || ios || tvos)

    var inLiveResizeFrame:Bool = false;

    /**
     * Draws a frame while the user resizes the window: the system holds the main thread
     * in its own loop (macOS live resize, Windows modal size loop), so `loop()` gets no
     * tick, and SDL asks the app to draw from its event watchers instead (an `EXPOSED`
     * event with data1 = 1). Without it the content stays at its former size until the
     * mouse is released. The events queued meanwhile are handled by the next loop tick.
     */
    function liveResizeFrame():Void {

        if (inLiveResizeFrame || app.shuttingDown || app.hasShutdown || window == null) return;
        inLiveResizeFrame = true;
        try {
            updateWindowMetrics();
            #if ((mac || windows || linux) && !(ios || tvos || android))
            // The window being resized may be another one: its size is read as well
            for (extra in extraWindows) updateExtraWindowMetrics(extra);
            #end
            #if (mac && !ios)
            if (debugResize) {
                debugResizeUntil = Timestamp.now() + 1.5;
                debugResizeLog('live resize frame');
            }
            #end
            var newTimestamp = timestamp();
            app.emitTick(newTimestamp);
            app.renderSkipped = false;
            app.emitRender();
            if (app.config.runtime.autoSwap && !app.renderSkipped) {
                #if ((mac || windows || linux) && !(ios || tvos || android))
                if (extraWindows.length == 0 && !swapIntervalDirty || presentExtraWindows()) windowSwap();
                #else
                windowSwap();
                #end
                if (showWindowAfterFrame) showWindow();
            }
            #if ((mac || windows || linux) && !(ios || tvos || android))
            if (extraWindows.length > 0) endExtraWindowsFrame();
            #end
            lastFrameTime = Timestamp.now();
        }
        catch (e:Dynamic) {
            inLiveResizeFrame = false;
            if (app.config.runtime.uncaughtErrorHandler != null) {
                app.config.runtime.uncaughtErrorHandler(e);
                return;
            }
            throw e;
        }
        inLiveResizeFrame = false;

    }

    #end

/// Mobile

    #if (android || ios || tvos)

    /** The last background or foreground event given to the app (see `handleSdlEventWatch`). */
    var lastBackgroundEvent:AppEventType = UNKNOWN;

    /**
     * Called by SDL from inside the call that tells it about the change of state (these
     * events are never queued): on the main thread on iOS (a notification of the run loop,
     * between two frames or while the loop pumps its events) and on Android (while the
     * loop pumps its events, where SDL then blocks until the app is resumed).
     */
    function handleSdlEventWatch(eventType:UInt32):Void {

        // (not named like the SDL event type: it would hide it, and every event would be UNKNOWN)
        var type:AppEventType = UNKNOWN;

        switch (eventType) {
            case SDL.SDL_EVENT_TERMINATING:
                type = TERMINATING;
            case SDL.SDL_EVENT_LOW_MEMORY:
                type = LOW_MEMORY;
            case SDL.SDL_EVENT_WILL_ENTER_BACKGROUND:
                type = WILL_ENTER_BACKGROUND;
            case SDL.SDL_EVENT_DID_ENTER_BACKGROUND:
                type = DID_ENTER_BACKGROUND;
                mobileInBackground = true;
            case SDL.SDL_EVENT_WILL_ENTER_FOREGROUND:
                type = WILL_ENTER_FOREGROUND;
                mobileInBackground = false;
            case SDL.SDL_EVENT_DID_ENTER_FOREGROUND:
                type = DID_ENTER_FOREGROUND;
            case _:
        }

        switch (type) {
            case WILL_ENTER_BACKGROUND | DID_ENTER_BACKGROUND | WILL_ENTER_FOREGROUND | DID_ENTER_FOREGROUND:
                // On iOS, SDL sends each of these twice in a row: once from its scene delegate
                // and once from the application notification it observes
                if (type == lastBackgroundEvent) return;
                lastBackgroundEvent = type;
            case _:
        }

        app.emitAppEvent(type);

    }

    #end

    #if (mac && !ios)
    /** Frame aligned smooth scrolling (`config.runtime.wheelResampling`), created on first use. */
    var wheelResampler:clay.WheelResampler = null;

    /** Phase given to the resampled steps: that of the last resampled event, as a movement. */
    var wheelResamplePhase:Int = 0;

    var wheelResampleWindowId:Int = 0;

    /** Fractional remainder of the resampled `mouseWheel` deltas (see sampleWheel()). */
    var wheelResampleAccX:Float = 0;

    var wheelResampleAccY:Float = 0;

    /** Seconds on the clock of the SDL event timestamps (`SDL_GetTicksNS`). */
    static inline function sdlTicks():Float {
        return untyped __cpp__('(double)SDL_GetTicksNS() / 1000000000.0');
    }

    /**
     * Gives the pixel deltas of a precise scroll event (trackpad, Magic Mouse) to the
     * resampler when `config.runtime.wheelResampling` is set. Returns `true` when the event
     * is resampled: its deltas come out of `sampleWheel()` on the beat of the frames.
     *
     * macOS sends these events on a clock of its own, about one per frame: now and then a
     * frame receives two and the next one none, so the content stops for a frame and then
     * jumps twice as far. See `clay.WheelResampler` (automatic mode: nothing changes while
     * the delivery stays even).
     */
    function resampleWheel(e:SDLEvent, phase:Int):Bool {

        if (!app.config.runtime.wheelResampling && (wheelResampler == null || !wheelResampler.active))
            return false;
        if (wheelResampler == null)
            wheelResampler = new clay.WheelResampler();

        final arrival = sdlTicks();
        var time:Float = untyped __cpp__('(double){0} / 1000000000.0', e.timestamp);
        if (!(time <= arrival && time >= arrival - 1.0))
            time = arrival;

        if (!wheelResampler.add(time, arrival, e.wheelX * 10.0, -e.wheelY * 10.0))
            return false;

        wheelResamplePhase = switch phase {
            case 1 | 2 | 8: 2; // gesture began or moved: a movement of the gesture
            case 5 | 6: 6; // momentum began or moved: a movement of the momentum
            case _: phase == 0 ? 0 : (phase == 3 || phase == 4 ? 2 : 6);
        };
        wheelResampleWindowId = Std.int(e.windowID);
        return true;

    }

    /**
     * Emits the resampled scroll step of this frame (see `resampleWheel()`), before the tick
     * so that it is handled in this frame's update like the events that came directly.
     */
    function sampleWheel():Void {

        if (!wheelResampler.sample(sdlTicks(), refreshPeriod()))
            return;

        final stepX = wheelResampler.stepX;
        final stepY = wheelResampler.stepY;
        if (skipMouseEvents)
            return;

        final ticks = sdlTicks() * 1000000.0;
        app.input.emitMouseScroll(stepX, stepY, 0, ticks, wheelResampleWindowId, wheelResamplePhase);

        // Same values as the direct events (wheelX * -5 with wheelX = deltaX / 10), the
        // fractions carried to the next step instead of rounded away
        wheelResampleAccX += -stepX * 0.5;
        wheelResampleAccY += stepY * 0.5;
        #if !clay_no_wheel_round
        final wheelX = Math.round(wheelResampleAccX);
        final wheelY = Math.round(wheelResampleAccY);
        #else
        final wheelX = wheelResampleAccX;
        final wheelY = wheelResampleAccY;
        #end
        wheelResampleAccX -= wheelX;
        wheelResampleAccY -= wheelY;
        if (wheelX != 0 || wheelY != 0)
            app.input.emitMouseWheel(wheelX, wheelY, ticks, wheelResampleWindowId);

    }

    /**
     * Forwards the scroll events whose deltas are both zero, which SDL drops
     * (`SDL_SendMouseWheel`), as `mouseScroll` events of zero pixels with
     * their phase: the fingers touching the trackpad, the end of a gesture
     * or of its momentum. No `mouseWheel` event goes with them.
     */
    function emitLoneScrollPhases():Void {
        var value = SDL.takeLoneScrollPhase();
        while (value >= 0) {
            if (!skipMouseEvents) {
                // Same unit as the timestamps of the SDL events above
                final ticks:Int = untyped __cpp__('(int)SDL_GetTicksNS()');
                app.input.emitMouseScroll(0, 0, 0, ticks / 1000.0, value >> 8, value & 0xFF);
            }
            value = SDL.takeLoneScrollPhase();
        }
    }
    #end

/// Helpers

    inline public static function timestamp():Float {

        return Timestamp.now() - timestampStart;

    }

    public static function defaultConfig():RuntimeConfig {

        return {
            uncaughtErrorHandler: null
        };

    }

}

#if ((mac || windows || linux) && !(ios || tvos || android))

/**
 * What the runtime keeps for a window opened with `SDLRuntime.createWindow`: what it keeps
 * in its own fields for the main window.
 */
@:headerCode('#include "linc_sdl.h"')
@:allow(clay.sdl.SDLRuntime)
private class SDLExtraWindow {

    /** The id SDL gave to the window (the `windowId` of its events). */
    var id:Int = 0;

    var window:SDLWindowPointer = null;

    /** Width in pixels */
    var w:Int = 0;

    /** Height in pixels */
    var h:Int = 0;

    /** Ratio from SDL window coordinates (mouse, window size) to pixels */
    var pixelDensity:Float = 1.0;

    /** Position in desktop coordinates, updated when the window moves */
    var posX:Int = 0;

    var posY:Int = 0;

    /** Minimum size in logical units (0: none) */
    var minW:Int = 0;

    var minH:Int = 0;

    var focused:Bool = false;

    /** See `SDLRuntime.focusCounter` */
    var focusOrder:Int = 0;

    /** Not shown yet, or hidden since (SDL events, and the calls that show and hide it) */
    var hidden:Bool = true;

    var minimized:Bool = false;

    var occluded:Bool = false;

    /** Fullscreen, by SDL or in a space of macOS */
    var fullscreen:Bool = false;

    /** Fullscreen asked through SDL (`setWindowFullscreenOf`) */
    var sdlFullscreen:Bool = false;

    /** Made current during the frame: presented at its end */
    var drawn:Bool = false;

    var resizable:Bool = true;

    var borderless:Bool = false;

    var borderlessShadow:Bool = false;

    var focusable:Bool = true;

    var utility:Bool = false;

    var alwaysOnTop:Bool = false;

    /** The id of the window this one stays above, or -1 */
    var parentId:Int = -1;

    var titleBarStyle:Int = 0;

    var titleBarButtonsX:Float = -1;

    var titleBarButtonsY:Float = -1;

    /** The hit regions as they were given (logical units), kept for a change of display scale. */
    var hitRegions:Array<Float> = [];

    #if (mac && gles_angle)
    /** Value of `maximumDrawableCount` last given to the Metal layer (0: none yet) */
    var appliedMaxDrawables:Int = 0;

    var maxDrawablesDirty:Bool = true;
    #end

    function new() {}

}

#end

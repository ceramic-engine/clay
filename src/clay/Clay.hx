package clay;

import clay.Config;
import clay.Types;
import haxe.Json;

using StringTools;

/**
 * Clay app
 */
class Clay {

/// Properties

    /**
     * Get Clay instance from anywhere with `Clay.app`
     */
    public static var app(default, null):Clay;

    /**
     * Clay config
     */
    public var config(default, null):Config;

    /**
     * Clay events handler
     */
    public var events(default, null):Events;

    /**
     * Clay io
     * (implementation varies depending on the target)
     */
    public var io(default, null):IO;

    /**
     * Clay assets
     */
    public var assets(default, null):Assets;

    /**
     * Clay audio
     */
    public var audio(default, null):Audio;

    /**
     * Clay input
     */
    public var input(default, null):Input;

    /**
     * Clay runtime
     * (implementation varies depending on the target)
     */
    public var runtime(default, null):Runtime;

    /**
     * Clay graphics driver for GPU resource management.
     * (implementation varies depending on the target)
     */
    public var graphics(get, set):GraphicsDriver;
    // This is stored as a static field because we know there will only
    // be one instance ever, so let's skip the indirect access entirely.
    static var _graphics:GraphicsDriver = null;
    inline function get_graphics():GraphicsDriver {
        return _graphics;
    }
    inline function set_graphics(graphics:GraphicsDriver):GraphicsDriver {
        return _graphics = graphics;
    }

    /** `true` if shut down has begun */
    public var shuttingDown(default, null):Bool = false;

    /** `true` if shut down has completed  */
    public var hasShutdown(default, null):Bool = false;

    /** The last known timestamp in seconds, or `-1` if not defined yet */
    public var timestamp(default, null):Float = -1;

    /**
     * App identifier
     */
    public var appId(default, null):String;

    /**
     * Optional name of the app storage folder, used as is (not split at its dots)
     * instead of the folder derived from `appId`. `null` when the `clay_app_storage_name`
     * define is not set, which keeps the folder derived from `appId`.
     */
    public var appStorageName(default, null):Null<String> = null;

    /**
     * Main window screen width, in logical units.
     * Rounded up so that it always covers the whole window (`screenWidth * screenDensity >= screenPixelWidth`)
     */
    public var screenWidth(default, null):Int;

    /**
     * Main window screen height, in logical units.
     * Rounded up so that it always covers the whole window (`screenHeight * screenDensity >= screenPixelHeight`)
     */
    public var screenHeight(default, null):Int;

    /**
     * Main window screen width, in actual pixels
     */
    public var screenPixelWidth(default, null):Int;

    /**
     * Main window screen height, in actual pixels
     */
    public var screenPixelHeight(default, null):Int;

    /**
     * Main window screen density (device pixel ratio)
     */
    public var screenDensity(default, null):Float;

    /**
     * Shared background queue
     */
    public var backgroundQueue(default, null):BackgroundQueue;

    public var immediateShutdown:Bool = false;

    /**
     * Set to true by the app's render handler when it drew nothing this frame:
     * the runtime then does not swap or present, and treats the app as idle.
     * The runtime resets it to false before each `emitRender`.
     */
    public var renderSkipped:Bool = false;

    /**
     * Whether continuous rendering is going on: every frame is drawn, or expected to be.
     * `true` by default (an app that draws every frame). An app that renders on demand sets
     * it to `false` at each tick while nothing animates: the web runtime then handles a
     * discrete input event at once instead of at the next animation frame
     * (`config.runtime.earlyTickOnInput`). Unlike `renderSkipped`, it stays `false` right
     * after a frame drawn once (a caret that blinks, a list that opens).
     */
    public var renderContinuous:Bool = true;

    /**
     * The throttled state of the loop (`config.idleUpdateRate`, off by default). Its rate and
     * delay are copied from the config at each tick.
     */
    public var throttle(default, null):IdleThrottle = new IdleThrottle();

    /**
     * Seconds from the tick that just ran to the next work the app has due (its next timer),
     * or -1 when none. Set by the app at each tick: a throttled loop does not wait past it.
     * Only read while `config.idleUpdateRate` is above 0.
     */
    public var nextWorkDelay:Float = -1;

    /**
     * Reads the throttle settings of the config and returns the interval to keep before the
     * next tick (see `IdleThrottle.interval()`), 0 when not throttled. Called by the
     * runtime once per tick, after it.
     */
    public function throttleInterval(now:Float, drawn:Bool):Float {

        var throttle = this.throttle;
        throttle.rate = config.idleUpdateRate;
        throttle.delay = config.idleDelay;
        throttle.sleepDelay = config.hiddenSleepDelay;
        return throttle.interval(now, drawn, renderContinuous);

    }

    /**
     * Used for update loop and update rate
     */
    var nextTick:Float = 0;

    /** Whether or not we are frozen, ignoring events i.e backgrounded/paused */
    public var freeze(default, set):Bool = false;
    function set_freeze(freeze:Bool):Bool {
        this.freeze = freeze;
        if (freeze) {
            events.freeze();
            audio.suspend();
        }
        else {
            events.unfreeze();
            audio.resume();
        }
        return freeze;
    }

    /** Whether or not the ready state has been reached */
    public var ready(default, null):Bool = false;

/// Lifecycle

    /**
     * Create a new Clay app
     * @param config Configuration to setup Clay app
     * @param events Events handler to get feedback from Clay
     */
    function new(configure:(config:Config)->Void, events:Events) {

        Clay.app = this;

        Runner.init();

        extractAppId();

        this.config = defaultConfig();
        configure(this.config);

        this.events = events;

        @:privateAccess io = new IO(this);
        Immediate.flush();

        @:privateAccess assets = new Assets(this);
        Immediate.flush();

        @:privateAccess audio = new Audio(this);
        Immediate.flush();

        @:privateAccess input = new Input(this);
        Immediate.flush();

        @:privateAccess runtime = new Runtime(this);
        Immediate.flush();

        @:privateAccess graphics = new GraphicsDriver();
        Immediate.flush();

        backgroundQueue = new BackgroundQueue();

        init();

    }

    function init() {

        Log.debug('Clay / init');

        io.init();
        Immediate.flush();

        audio.init();
        Immediate.flush();

        input.init();
        Immediate.flush();

        runtime.init();
        Immediate.flush();

        Log.debug('Clay / ready');
        runtime.ready();
        Immediate.flush();

        audio.ready();
        Immediate.flush();

        timestamp = Runtime.timestamp();
        ready = true;
        nextTick = timestamp;

        updateScreen();

        events.ready();

        var shouldExit = runtime.run();
        if (shouldExit && !(hasShutdown || shuttingDown)) {
            shutdown();
        }

    }

    public function shutdown() {

        if (shuttingDown) {
            Log.debug('Clay / shutdown() called again, already shutting down - ignoring');
            return;
        }

        if (hasShutdown) {
            throw 'Clay / calling shutdown() more than once is disallowed';
        }

        shuttingDown = true;

        if (!terminatingEmitted) {
            // The app ends (quit event, window closed, explicit shutdown):
            // tell it while everything still works
            terminatingEmitted = true;
            events.appEvent(AppEventType.TERMINATING);
        }

        io.shutdown();
        audio.shutdown();
        input.shutdown();

        runtime.shutdown(immediateShutdown);

        Log.debug('Clay / shutdown');

        hasShutdown = true;

    }

/// Internal events

    function emitQuit():Void {

        shutdown();

    }

    function shouldUpdate(newTimestamp:Float):Bool {

        // Cap update rate if needed
        if (config.updateRate > 0) {
            if (newTimestamp < nextTick) {
                return false;
            }

            while (nextTick <= newTimestamp) {
                nextTick += config.updateRate;
            }
        }
        else {
            nextTick = newTimestamp;
        }

        return true;

    }

    function emitTick(newTimestamp:Float):Void {

        if (freeze)
            return;

        #if clay_native
        // The throttle (`config.idleUpdateRate`) replaces the sleep while unfocused
        if (windowInBackground && config.window.backgroundSleep != 0 && config.idleUpdateRate <= 0) {
            Sys.sleep(config.window.backgroundSleep);
        }
        #end

        Runner.tick();

        Immediate.flush();

        updateScreen();

        if (!shuttingDown && ready) {
            var delta = newTimestamp - timestamp;
            timestamp = newTimestamp;

            audio.tick(delta);
            events.tick(delta);
        }

    }

    function emitRender():Void {

        if (freeze)
            return;

        if (!shuttingDown && ready) {
            events.render();
        }

    }

    function emitWindowEvent(type:WindowEventType, timestamp:Float, windowId:Int, x:Int, y:Int):Void {

        switch type {
            case FOCUS_GAINED:
                throttle.focusChanged(true);
                // A window that gets the focus is on screen
                windowOccluded = false;
            case FOCUS_LOST:
                throttle.focusChanged(false);
            case HIDDEN:
                windowHidden = true;
            case SHOWN:
                windowHidden = false;
            case MINIMIZED:
                windowMinimized = true;
            case RESTORED:
                windowMinimized = false;
            case OCCLUDED:
                windowOccluded = true;
            case EXPOSED:
                windowOccluded = false;
            case _:
        }
        var visible = otherWindowVisible || (!windowHidden && !windowMinimized && !windowOccluded);
        if (visible != windowVisible) {
            windowVisible = visible;
            throttle.visibilityChanged(visible);
        }
        throttle.markActive();

        #if clay_native
        switch type {
            case MINIMIZED:
                audio.suspend();
            case RESTORED:
                audio.resume();
            case FOCUS_GAINED:
                windowInBackground = false;
            case FOCUS_LOST:
                windowInBackground = true;
            case _:
        }
        #end

        events.windowEvent(type, timestamp, windowId, x, y);

    }

    /** Whether `events.appEvent(TERMINATING)` was already called (it is called once). */
    var terminatingEmitted:Bool = false;

    function emitAppEvent(type:AppEventType):Void {

        if (type == AppEventType.TERMINATING) {
            if (terminatingEmitted) return;
            terminatingEmitted = true;
        }

        events.appEvent(type);

    }

/// Internal

    var windowInBackground = false;

    /**
     * Whether the window is visible: not hidden, not minimized and not fully covered by other
     * windows or on another space (`OCCLUDED`, emitted by macOS among others). Updated with
     * the window events, before `events.windowEvent()`.
     */
    public var windowVisible(default, null):Bool = true;

    var windowHidden = false;

    var windowMinimized = false;

    var windowOccluded = false;

    /**
     * Set by a runtime that has more windows than the main one (see `BaseRuntime`): one of
     * the other windows is on screen. The app is then visible whatever the main window is.
     */
    var otherWindowVisible = false;

    function extractAppId():Void {

        var rawAppId:String = Macros.definedValue('clay_app_id');
        if (rawAppId.startsWith('"')) {
            this.appId = Json.parse(rawAppId);
        }
        else {
            this.appId = rawAppId;
        }

        var rawStorageName:Null<String> = Macros.definedValue('clay_app_storage_name');
        if (rawStorageName != null && rawStorageName.startsWith('"')) {
            rawStorageName = Json.parse(rawStorageName);
        }
        this.appStorageName = StorageNames.normalize(rawStorageName);

    }

    function defaultConfig():Config {

        return {
            runtime: Runtime.defaultConfig(),
            window: defaultWindowConfig(),
            render: defaultRenderConfig()
        };

    }

    function defaultWindowConfig():WindowConfig {

        var window:WindowConfig = {
            trueFullscreen: false,
            fullscreen: false,
            borderless: false,
            resizable: true,
            x: 0x1FFF0000,
            y: 0x1FFF0000,
            width: 960,
            height: 640,
            title: 'clay app',
            noInput: false,
            backgroundSleep: 1/15
        };

        #if (ios || android)
        window.fullscreen = true;
        window.borderless = true;
        #end

        return window;

    }

    function defaultRenderConfig():RenderConfig {

        return {
            depth: 0,
            stencil: 0,
            antialiasing: 0,
            redBits: 8,
            greenBits: 8,
            blueBits: 8,
            alphaBits: 8,
            defaultClear: { r:0, g:0, b:0, a:1 },
            #if clay_sdl
            opengl: {
            #if (ios || android || gles_angle)
                major: 2, minor: 0,
                profile: OpenGLProfile.GLES
            #else
                // Desktop GL without ANGLE (any OS): request a CORE 3.3+ context. 3.3 is
                // the minimum for the `#version 300 es` → `#version 330` shader patching
                // (see GLGraphicsDriver.patchGlslVersion); the created context may report
                // higher (macOS core answers 4.1). The default COMPATIBILITY profile is
                // not an option: macOS caps it at GL 2.1, which cannot run GLES3-style
                // shaders at all. Legacy version-less shaders are adapted to core at
                // load time (same patching function).
                major: 3, minor: 3,
                profile: OpenGLProfile.CORE
            #end
            },
            #elseif clay_web
            webgl: {
                version: 1
            }
            #end
        };

    }

    function defaultRuntimeConfig():RuntimeConfig {

        #if clay_sdl
        return {
            uncaughtErrorHandler: null
        };
        #elseif clay_web
        return {
        };
        #else
        return Runtime.defaultConfig();
        #end

    }

    function copyWindowConfig(config:WindowConfig):WindowConfig {

        return {
            fullscreen: config.fullscreen,
            trueFullscreen: config.trueFullscreen,
            resizable: config.resizable,
            borderless: config.borderless,
            borderlessShadow: config.borderlessShadow,
            x: config.x,
            y: config.y,
            width: config.width,
            height: config.height,
            title: '' + config.title,
            minWidth: config.minWidth,
            minHeight: config.minHeight,
            startsHidden: config.startsHidden,
            titleBarStyle: config.titleBarStyle,
            titleBarButtonsX: config.titleBarButtonsX,
            titleBarButtonsY: config.titleBarButtonsY,
            noInput: config.noInput,
            backgroundSleep: config.backgroundSleep
        };

    }

    function copyRenderConfig(config:RenderConfig):RenderConfig {

        return {
            depth: config.depth,
            stencil: config.stencil,
            antialiasing: config.antialiasing,
            redBits: config.redBits,
            greenBits: config.greenBits,
            blueBits: config.blueBits,
            alphaBits: config.alphaBits,
            defaultClear: {
                r: config.defaultClear.r,
                g: config.defaultClear.g,
                b: config.defaultClear.b,
                a: config.defaultClear.a
            },
            maxDrawables: config.maxDrawables,
            waitDrawableFirst: config.waitDrawableFirst,
            waitDrawableFirstSlowFrames: config.waitDrawableFirstSlowFrames,
            waitDrawableFirstFastFrames: config.waitDrawableFirstFastFrames,
            waitDrawableFirstBackoffCap: config.waitDrawableFirstBackoffCap,
            framePacing: config.framePacing,
            framePacingFloor: config.framePacingFloor,
            framePacingMultiple: config.framePacingMultiple,
            framePacingWindow: config.framePacingWindow,
            framePacingMinWindow: config.framePacingMinWindow,
            #if clay_sdl
            opengl: {
                major: config.opengl.major,
                minor: config.opengl.minor,
                profile: config.opengl.profile
            }
            #elseif clay_web
            webgl: {
                version: config.webgl.version
            }
            #end
        }

    }

    function updateScreen():Void {

        screenDensity = app.runtime.windowDevicePixelRatio();
        screenPixelWidth = app.runtime.windowWidth();
        screenPixelHeight = app.runtime.windowHeight();

        // Rounded up: the logical area covers every pixel of the window
        // (see ScreenMetrics.logicalSize())
        screenWidth = ScreenMetrics.logicalSize(screenPixelWidth, screenDensity);
        screenHeight = ScreenMetrics.logicalSize(screenPixelHeight, screenDensity);

    }

}

package clay.web;

import clay.Config;
import clay.ScreenMetrics;
import clay.Types;
import clay.opengl.GL;

typedef WindowHandle = js.html.CanvasElement;

@:access(clay.Clay)
@:access(clay.Input)
@:access(clay.Screen)
class WebRuntime extends clay.base.BaseRuntime {

/// Properties

    /** internal start time, allowing 0 based time values */
    static var timestampStart:Float = 0.0;

    /** The window id to use for events */
    static inline var webWindowId:Int = 1;

    public var gamepadsSupported:Bool = false;

    /** The runtime window canvas */
    public var window:WindowHandle;

    /**
     * The actual webgl version being used by the runtime
     */
    public var webglVersion(default, null):Float = 1.0;

    /**
     * For advanced usage: disable handling of mouse events
     */
    public var skipMouseEvents:Bool = false;

    /**
     * For advanced usage: disable handling of keyboard events
     */
    public var skipKeyboardEvents:Bool = false;

    /**
     * The DOM keyboard event being dispatched, while `keyDown()` and `keyUp()`
     * events are emitted from it, `null` otherwise. Lets event handlers read
     * more details from it (like the produced character in `key`).
     */
    public var currentKeyEvent(default, null):js.html.KeyboardEvent = null;

/// Internal

    /** The window x position.
        Internal, set by update_window_bounds */
    var windowX:Int = 0;

    /** The window y position.
        Internal, set by update_window_bounds */
    var windowY:Int = 0;

    var windowW:Int;

    var windowH:Int;

    var windowDpr:Float = 1.0;

    /** Exact size of the canvas box in device pixels, when the browser reports it
        (ResizeObserver with device-pixel-content-box), or -1 */
    var devicePixelWidth:Int = -1;

    var devicePixelHeight:Int = -1;

    /**
     * Whether the size of the canvas may have changed since `updateWindowBounds()`
     * last read its bounds: set by a `ResizeObserver` on the canvas and by the
     * window's `resize` event (always true without `ResizeObserver`).
     */
    var windowBoundsDirty:Bool = true;

    /** Whether a `ResizeObserver` watches the canvas. */
    var windowResizeObserved:Bool = false;

    /** Frames since `updateWindowBounds()` last read the bounds of the canvas. */
    var framesSinceBoundsCheck:Int = 0;

    /**
     * A move of the canvas with no change of its size (the page layout around it)
     * fires no event: its bounds are read again at least every this many frames,
     * and before a mouse event that comes after a frame that did not read them.
     */
    static inline final WINDOW_BOUNDS_CHECK_FRAMES:Int = 30;

    var touches:IntMap<{x:Float, y:Float}> = new IntMap();

    var gamepadButtonCache:Array<Array<Float>>;

    var gamepadAxisCache:Array<Array<Float>>;

    var pendingKeyUps:Array<Dynamic> = [];

    var keyDownStates = new IntMap<Bool>();

    var didEmitTickOnce = false;

    var nextFrameCallbacks:Array<()->Void> = [];

    /**
     * The last intervals between animation frames (seconds), in a ring, and the same
     * values sorted: their median is the refresh period of the display (see `shouldTick()`).
     */
    var frameIntervals:Array<Float> = [for (_ in 0...FRAME_INTERVAL_COUNT) 0.0];

    var sortedFrameIntervals:Array<Float> = [for (_ in 0...FRAME_INTERVAL_COUNT) 0.0];

    var frameIntervalIndex:Int = 0;

    var frameIntervalCount:Int = 0;

    var lastFrameTimestamp:Float = -1;

    /** Evens the times of the animation frames (`config.runtime.evenFrameTimes`). */
    var frameClock:FrameClock = new FrameClock();

    /**
     * A tick every this many animation frames, to update at the target rate (`config.updateRate`)
     * on a beat of the display. The divider found from the refresh period is taken once it has
     * been the same for `FRAME_DIVIDER_SETTLE_FRAMES` frames.
     */
    var frameDivider:Int = 1;

    var frameDividerCandidate:Int = 1;

    var frameDividerCandidateFrames:Int = 0;

    var framesSinceTick:Int = 0;

    static inline final FRAME_INTERVAL_COUNT:Int = 15;

    static inline final FRAME_DIVIDER_SETTLE_FRAMES:Int = 30;

    /**
     * Early tick on input (`config.runtime.earlyTickOnInput`, on by default). While no
     * continuous rendering is going on (see `Clay.renderContinuous`: only an app that
     * renders on demand is ever in that state), a discrete input event (key, text, mouse
     * button, touch down or up) is handled at once: a tick and a render are run from the
     * event handler instead of at the next animation frame, at most once per refresh
     * period. Whatever is refused is handled by the next animation frame, as when the
     * setting is off. See `earlyTick()`.
     */

    /** Time (`tickClock()`) of the last early tick, or -1 */
    var lastEarlyTick:Float = -1;

    /** Whether an early tick ran since the last animation frame */
    var earlyTickSinceFrame:Bool = false;

    /**
     * Whether the time ticked is ahead of the frame times given by the browser: after an
     * early tick, until an animation frame comes with a time of its own after it (frames
     * that queued up behind a long early tick come with times in the past)
     */
    var tickedAheadOfFrames:Bool = false;

    /** Whether a composition is going on in an editable element (between `compositionstart` and `compositionend`) */
    var composing:Bool = false;

    /**
     * How far the frame times given by the browser run ahead of the clock of the page
     * (`timestamp()`), in seconds, as of the last animation frame. 0 when they do not, which
     * is what the specification says: the time of a frame is in the past when its callback
     * runs. Measured in Electron 33 on macOS, in a window shown on a 60 Hz display: 22.6 to
     * 23.5 ms ahead (the time the frame is expected to be shown at, it seems). Ticks are
     * given the times of the frames, so a tick made from an input handler has to tell its
     * time on that scale too (`tickClock()`): with the clock of the page, the time of the
     * last tick looked like the future for as long as that lead, and every early tick asked
     * within it was refused as coming "too soon".
     */
    var frameClockLead:Float = 0;

    /** Whether an input event was given to the app since the last early tick */
    var eventSinceEarlyTick:Bool = false;

    /** Whether an early tick is waiting in a task (composing `input`, see `deferEarlyTick()`) */
    var earlyTickDeferred:Bool = false;

    /** Whether a tick or a render is running (an event dispatched from inside one never ticks) */
    var inFrame:Bool = false;

    /** Number of animation frames drawn in a row, up to `EARLY_TICK_MAX_DRAWN_FRAMES` */
    var drawnFramesInARow:Int = 0;

    /** Number of early ticks made so far (diagnostics) */
    public var earlyTickCount(default, null):Int = 0;

    /**
     * Number of discrete events that came while nothing rendered continuously and were left
     * to the next animation frame because an early tick already ran in this refresh period
     * (diagnostics)
     */
    public var earlyTickRefusedCount(default, null):Int = 0;

    /**
     * Number of discrete events left to the next animation frame because they came less than
     * `EARLY_TICK_MIN_DELTA` after the time of the last tick (diagnostics)
     */
    public var earlyTickTooSoonCount(default, null):Int = 0;

    /**
     * Number of animation frames that did not tick because they came less than
     * `EARLY_TICK_MIN_DELTA` after an early tick, with nothing new to handle (diagnostics)
     */
    public var earlyTickMergedFrameCount(default, null):Int = 0;

    /**
     * No early tick less than this (seconds) after the time of the last tick. An animation
     * frame that comes less than this after an early tick does not tick again, unless
     * something happened since: no tick gets a tiny delta for nothing.
     */
    static inline final EARLY_TICK_MIN_DELTA:Float = 0.001;

    /**
     * This many animation frames drawn in a row count as continuous rendering, whatever
     * `Clay.renderContinuous` says (an app that requests a render at every frame without
     * saying that it animates): no early tick then. One drawn frame (a caret that blinks, a
     * list that opens) does not prevent the early tick of the key that follows.
     */
    static inline final EARLY_TICK_MAX_DRAWN_FRAMES:Int = 2;


    /**
     * Right mouse button state as seen by clay.
     *
     * Chromium 130 on macOS (Electron 33) dispatches `mousedown` and `contextmenu` for the right button
     * and nothing else: no `mouseup`, no `pointerup`, no `auxclick`, and no event at all while the button
     * is held. Chromium 112 (Electron 24) still dispatched the release. A right button drag is therefore
     * impossible there, but the button state can still be kept consistent: the release is emitted as soon
     * as a mouse event reports the button as no longer held (see `syncRightButton()`).
     */
    var rightButtonDown:Bool = false;

    /**
     * The windows opened with `createWindow()` (see "More windows than the main one"),
     * in the order they were opened.
     */
    var childWindows:Array<WebChildWindow> = [];

    /** The id the next window opened gets: the main one keeps `webWindowId`. */
    var nextWindowId:Int = webWindowId + 1;

    /** The window made current that is not the main one, or null (see `makeWindowCurrent()`). */
    var currentChild:WebChildWindow = null;

    /**
     * Whether the canvas holds more than the main window: an area above it for what is
     * drawn for the other windows. The size of the main window is then
     * `mainPixelWidth` by `mainPixelHeight`, not the size of the canvas.
     */
    var canvasEnlarged:Bool = false;

    var mainPixelWidth:Int = 0;

    var mainPixelHeight:Int = 0;

    /** The `object-view-box` given to the canvas while it is enlarged, or null. */
    var canvasViewBox:String = null;

    /** Whether the size the canvas needs may have changed (a window opened, closed or resized). */
    var canvasBackingDirty:Bool = false;

    /** Whether `events.render()` is running: the canvas is not resized then, it would clear what was drawn. */
    var inRender:Bool = false;

    /** Whether an animation frame is requested, and from which window (null: the main page). */
    var framePending:Bool = false;

    var frameChild:WebChildWindow = null;

    var frameRequestId:Int = 0;

    /** The window a key or text event being handled came to, when not the main one. */
    var eventChild:WebChildWindow = null;

    /** The window the last wheel event came to. */
    var wheelWindowId:Int = webWindowId;

    /**
     * What opens and moves the windows of the desktop for the page (Electron: the
     * exports of the main process of the Ceramic runner, found by `resolveWindowHost()`).
     * Another host can be given here before the first call that needs it.
     */
    public var windowHost:Dynamic = null;

    var windowHostResolved:Bool = false;

/// Lifecycle

    override function init() {

        timestampStart = (js.Browser.window.performance.now() / 1000.0);
        name = 'web';

        initGamepads();

    }

    override function ready() {

        createMainWindow();

        Log.debug('Web / ready');

    }

    override function run():Bool {

        Log.debug('Web / run');

        loop(0);

        return false;

    }

    /**
     * Runtime loop, run at every frame
     */
    function loop(t:Float = 0.016):Bool {

        if (app.hasShutdown)
            return false;

        framePending = false;
        if (!app.shuttingDown) {
            requestFrame();
        }

        if (nextFrameCallbacks.length > 0) {
            final cbs = [];
            while (nextFrameCallbacks.length > 0) {
                cbs.push(nextFrameCallbacks.shift());
            }
            for (i in 0...cbs.length) {
                cbs[i]();
            }
        }

        if (app.ready) {

            if (gamepadsSupported)
                pollGamepads();

            // getBoundingClientRect() and the page offsets cost a layout read
            // each: only when something may have moved or resized
            framesSinceBoundsCheck++;
            if (windowBoundsDirty || framesSinceBoundsCheck >= WINDOW_BOUNDS_CHECK_FRAMES || windowDevicePixelRatio() != windowDpr)
                updateWindowBounds();

            if (childWindows.length > 0 || canvasEnlarged)
                updateChildWindows();

        }

        // The time of the frame given by the browser (on the beat of the display), never
        // behind the time already ticked
        var newTimestamp = t > 0 ? t / 1000.0 - timestampStart : timestamp();
        if (t > 0) {
            var lead = newTimestamp - timestamp();
            frameClockLead = lead > 0 ? lead : 0;

            // The times of the browser are a little off the pace of the display: the time
            // that went by is counted in refresh periods instead (see `clay.FrameClock`)
            var evenTimestamp = frameClock.next(newTimestamp);
            if (app.config.runtime.evenFrameTimes)
                newTimestamp = evenTimestamp;
        }

        // Throttled (`config.idleUpdateRate`, off by default): nothing to do in this frame
        if (throttleInterval > 0 && skipThrottledFrame(newTimestamp)) {
            recordFrameTime(newTimestamp);
            return true;
        }

        // Only after an early tick (see `earlyTick()`), never when `earlyTickOnInput` is off
        var afterEarlyTick = earlyTickSinceFrame || tickedAheadOfFrames;
        var frameTimestamp = newTimestamp;
        var leftToNextFrame = false;
        if (afterEarlyTick) {
            earlyTickSinceFrame = false;
            // The refresh period is measured on the frame times given by the browser, which
            // an early tick does not move
            if (frameTimestamp < lastFrameTimestamp)
                frameTimestamp = lastFrameTimestamp;
            // The early tick ran after the time of this frame (its event was dispatched in
            // the same frame, before this callback, or this frame queued up behind it):
            // the time that really passed since, instead of a delta of zero
            tickedAheadOfFrames = (newTimestamp <= app.timestamp);
            if (tickedAheadOfFrames)
                newTimestamp = tickClock();
            var sinceLastTick = newTimestamp - app.timestamp;
            if (sinceLastTick <= 0) {
                // No time passed for the clock (browsers that round it): never a tick with
                // a delta of zero, the next frame handles whatever came since
                leftToNextFrame = true;
            }
            else if (sinceLastTick < EARLY_TICK_MIN_DELTA && !eventSinceEarlyTick && !app.events.renderPending()) {
                // Nothing came since the early tick: its work is done, and what a tick does
                // by itself (timers, animations) is left to the next frame instead of being
                // run with a tiny delta
                leftToNextFrame = true;
            }
            if (leftToNextFrame)
                earlyTickMergedFrameCount++;
            else
                eventSinceEarlyTick = false;
        }

        if (newTimestamp < app.timestamp)
            newTimestamp = app.timestamp;

        inFrame = true;

        var ticked = shouldTick(afterEarlyTick ? frameTimestamp : newTimestamp);
        if (leftToNextFrame && ticked) {
            // The next frame ticks in its place
            ticked = false;
            framesSinceTick = frameDivider - 1;
        }
        if (ticked) {
            if (wheelResampler != null)
                sampleWheel(newTimestamp);
            didEmitTickOnce = true;
            earlyTickDeferred = false;
            app.emitTick(newTimestamp);
        }

        clearPendingKeyUps();

        // A frame without a tick would draw the same image again
        if (ticked || !didEmitTickOnce) {
            // When the app draws nothing (it then sets `renderSkipped`), nothing else
            // touches the GL context here and the browser keeps the image of the canvas
            app.renderSkipped = false;
            emitRender();
            if (app.renderSkipped)
                drawnFramesInARow = 0;
            else if (drawnFramesInARow < EARLY_TICK_MAX_DRAWN_FRAMES)
                drawnFramesInARow++;
            if (ticked)
                throttleInterval = app.throttleInterval(newTimestamp, !app.renderSkipped);
        }
        else if (frameDivider > 1 && framesSinceTick > 0 && app.config.runtime.redrawBetweenUpdates) {
            // A frame between two updates, at a target rate under the one of the display: the
            // same image is drawn again, or the browser does not show the images of the
            // updates evenly (see `WebConfig.redrawBetweenUpdates`). An app that draws on
            // demand has nothing to draw here, and draws nothing
            app.renderSkipped = false;
            emitRender();
        }

        inFrame = false;

        return true;

    }

    /**
     * Called at the end of the handler of a discrete input event, once the event was given
     * to the app (`config.runtime.earlyTickOnInput`): ticks and renders now, at most once
     * per refresh period, when no continuous rendering is going on. The draw made here is
     * shown by the browser at its next frame; the animation frame that follows ticks with
     * the time passed since and finds nothing new to draw. Whatever is refused here is
     * handled by the next animation frame, as when the setting is off.
     * Returns whether it ticked.
     */
    function earlyTick():Bool {

        if (!app.config.runtime.earlyTickOnInput)
            return false;

        // Something for the animation frame that follows an early tick (see `loop()`)
        eventSinceEarlyTick = true;

        if (inFrame || !app.ready || app.shuttingDown || app.hasShutdown || app.freeze || !didEmitTickOnce)
            return false;

        // Only when no continuous rendering is going on: the app renders on demand and
        // nothing animates (`Clay.renderContinuous`, kept up to date by the app at each
        // tick, true for an app that draws every frame), and the last animation frames
        // were not all drawn. A frame drawn just before (a caret that blinks, a list that
        // opens) does not prevent it. Otherwise the loop is on the beat of the display
        // and the next animation frame handles the event.
        if (app.renderContinuous || drawnFramesInARow >= EARLY_TICK_MAX_DRAWN_FRAMES)
            return false;

        // With a fixed update rate, the ticks stay on their beat (same rule as the native loop)
        if (app.config.updateRate > 0 || frameIntervalCount == 0)
            return false;

        var now = tickClock();
        if (lastEarlyTick >= 0 && now - lastEarlyTick < refreshPeriod()) {
            earlyTickRefusedCount++;
            return false;
        }

        // Never a delta of zero or below, and no tiny one: the time of the last tick is the
        // time of an animation frame, in the past, but the event can come right after it,
        // and a browser that rounds its clock can give the same value again (the clock of
        // a tick made while the page was hidden differs too). The next frame handles it.
        if (now - app.timestamp < EARLY_TICK_MIN_DELTA) {
            earlyTickTooSoonCount++;
            return false;
        }

        lastEarlyTick = now;
        earlyTickSinceFrame = true;
        eventSinceEarlyTick = false;
        earlyTickDeferred = false;
        earlyTickCount++;

        // The sizes of the other windows are read at the start of a frame
        if (childWindows.length > 0 || canvasEnlarged)
            updateChildWindows();

        inFrame = true;

        app.emitTick(now);

        // Same order as a frame: the key ups kept for "the next frame" come after the tick
        clearPendingKeyUps();

        // Not counted in `drawnFramesInARow`: only animation frames are
        app.renderSkipped = false;
        emitRender();

        inFrame = false;

        return true;

    }

    /**
     * The time now on the scale of the times ticks are given: the clock of the page, moved
     * by how far the frame times of the browser run ahead of it (see `frameClockLead`).
     */
    inline function tickClock():Float {

        return timestamp() + frameClockLead;

    }

    /**
     * An event that never ticks early (mouse move, wheel, touch move) was given to the app:
     * the animation frame that follows an early tick has something to handle.
     */
    inline function noteEventForEarlyTick():Void {

        if (earlyTickSinceFrame)
            eventSinceEarlyTick = true;

    }

    /**
     * An early tick in a task run right after the current one. Used for the `input` events
     * of a composition: the browser sends `compositionend` (the commit) in the same task as
     * the last of them in Chromium and WebKit, and the commit must not find the early tick
     * of the period already taken by the composed text it replaces. `compositionend` ticks
     * at once, which cancels this one; so does an animation frame that comes first.
     */
    function deferEarlyTick():Void {

        if (earlyTickDeferred || !app.config.runtime.earlyTickOnInput)
            return;

        earlyTickDeferred = true;
        js.Browser.window.setTimeout(function() {
            if (earlyTickDeferred) {
                earlyTickDeferred = false;
                earlyTick();
            }
        }, 0);

    }

    /**
     * Whether the browser is expected to send a text event (`keypress`, then `input` when
     * an editable element has the focus, or composition events) for this `keydown`. The
     * early tick is then left to that event, so the key and its text are handled in one
     * tick. When the text event never comes, the next animation frame handles the key.
     */
    function keyDownExpectsText(ev:js.html.KeyboardEvent):Bool {

        if (ev.defaultPrevented)
            return false;

        // IME (229: the key is processed by the input method) and dead keys
        var key:String = ev.key;
        if (ev.isComposing || ev.keyCode == 229 || key == 'Dead' || key == 'Process')
            return true;

        if (key == null || key.length != 1)
            return false;

        // A shortcut, unless ctrl comes from AltGr (reported as ctrl + alt on Windows)
        if (ev.metaKey)
            return false;
        if (ev.ctrlKey && !ev.getModifierState('AltGraph'))
            return false;

        return true;

    }

    /** Whether an editable element has the focus: a `keypress` is then followed by `input`. */
    function editableHasFocus():Bool {

        // In the document of the window the event came to
        var active:Dynamic = (eventChild != null ? eventChild.document : js.Browser.document).activeElement;
        if (active == null)
            return false;
        var tag:String = active.tagName;
        return tag == 'TEXTAREA' || tag == 'INPUT' || active.isContentEditable == true;

    }

    /** `input`, `compositionstart` and `compositionend`, seen at the document after the listeners of their target */
    function handleTextEventForEarlyTick(ev:js.html.Event) {

        if (skipKeyboardEvents)
            return;

        var type = ev.type;
        if (type == 'compositionstart') {
            composing = true;
            noteEventForEarlyTick();
            return;
        }
        if (type == 'compositionend') {
            composing = false;
        }
        else if (type == 'input') {
            // Composed text (not committed yet), in the event orders of Chromium (every
            // `input` comes before `compositionend`, with `isComposing`), of WebKit
            // (`deleteCompositionText` and `insertFromComposition` come with `isComposing`
            // false, before `compositionend`) and of Firefox (an `insertCompositionText`
            // comes after `compositionend`)
            var inputType:String = untyped ev.inputType;
            if (composing || untyped ev.isComposing == true || (inputType != null && inputType.indexOf('Composition') != -1)) {
                noteEventForEarlyTick();
                deferEarlyTick();
                return;
            }
        }

        earlyTick();

    }

    /**
     * Whether the animation frame at `newTimestamp` ticks. At a target update rate, the
     * ticks follow the display instead of a clock: every `frameDivider` frames, the largest
     * divider of the refresh rate that keeps at least the target rate (every frame at 60 Hz
     * for 60 fps, every other frame at 120 Hz or 144 Hz). Comparing frame times to a clock
     * instead would skip a frame whenever one comes a little early, and then make up for it
     * with a double step: uneven motion, in waves as the display and the clock drift apart.
     */
    function shouldTick(newTimestamp:Float):Bool {

        recordFrameTime(newTimestamp);

        var updateRate = app.config.updateRate;
        if (updateRate > 0 && frameIntervalCount > 0) {
            // The period measured over many frames when there is one: the median of the last
            // few intervals moves with the times of the browser, enough at 120 Hz to find one
            // frame for each update instead of two, for a moment
            var period = frameClock.period > 0 && app.config.runtime.evenFrameTimes ? frameClock.period : refreshPeriod();
            var candidate = Math.floor(updateRate / period + 0.1);
            if (candidate < 1)
                candidate = 1;
            if (candidate == frameDivider) {
                frameDividerCandidateFrames = 0;
            }
            else if (candidate != frameDividerCandidate) {
                frameDividerCandidate = candidate;
                frameDividerCandidateFrames = 1;
            }
            else if (++frameDividerCandidateFrames >= FRAME_DIVIDER_SETTLE_FRAMES) {
                frameDivider = candidate;
                frameDividerCandidateFrames = 0;
            }
        }
        else {
            frameDivider = 1;
        }

        framesSinceTick++;
        if (framesSinceTick < frameDivider)
            return false;
        framesSinceTick = 0;
        return true;

    }

    /** The time of an animation frame: measures the refresh period. */
    function recordFrameTime(newTimestamp:Float):Void {

        if (lastFrameTimestamp >= 0 && newTimestamp > lastFrameTimestamp) {
            frameIntervals[frameIntervalIndex] = newTimestamp - lastFrameTimestamp;
            frameIntervalIndex = (frameIntervalIndex + 1) % FRAME_INTERVAL_COUNT;
            if (frameIntervalCount < FRAME_INTERVAL_COUNT)
                frameIntervalCount++;
        }
        lastFrameTimestamp = newTimestamp;

    }

    /**
     * Interval to keep between the last tick and the next one while throttled
     * (`config.idleUpdateRate`, see `clay.IdleThrottle`), 0 when not throttled. Given by
     * `Clay.throttleInterval()` after each tick of an animation frame.
     */
    var throttleInterval:Float = 0;

    /**
     * While throttled: whether the animation frame at `now` skips its tick and its render.
     * It does not when something happened since the last tick (an input or window event,
     * work posted with `Runner.runInMain`, a render request), when the interval passed, or
     * when the next timer of the app is due.
     */
    function skipThrottledFrame(now:Float):Bool {

        if (!app.ready || !didEmitTickOnce || earlyTickSinceFrame || tickedAheadOfFrames)
            return false;
        if (app.throttle.activityPending || app.events.renderPending()) {
            throttleInterval = 0;
            return false;
        }
        var since = now - app.timestamp;
        // Half a period early: the frame that comes closest to the interval ticks
        var half = frameIntervalCount > 0 ? refreshPeriod() * 0.5 : 0.008;
        if (since >= throttleInterval - half)
            return false;
        var work = app.nextWorkDelay;
        if (work >= 0 && since >= work)
            return false;
        return true;

    }

    /**
     * The refresh period of the display (seconds): the median of the last intervals between
     * frames, which a slow frame or a missed one does not move.
     */
    function refreshPeriod():Float {

        var count = frameIntervalCount;
        for (i in 0...count) {
            var value = frameIntervals[i];
            var j = i;
            while (j > 0 && sortedFrameIntervals[j - 1] > value) {
                sortedFrameIntervals[j] = sortedFrameIntervals[j - 1];
                j--;
            }
            sortedFrameIntervals[j] = value;
        }
        return sortedFrameIntervals[count >> 1];

    }

/// Internal

    /** The main window: the canvas of the page (`createWindow()` opens the other ones). */
    function createMainWindow() {

        var config = app.config.window;
        window = js.Browser.document.createCanvasElement();

        // For High DPI, we scale the config sizes
        windowDpr = windowDevicePixelRatio();
        window.width = Math.round(config.width * windowDpr);
        window.height = Math.round(config.height * windowDpr);

        // These are in css device pixels
        windowW = config.width;
        windowH = config.height;
        window.style.width = config.width + 'px';
        window.style.height = config.height + 'px';

        // This is typically required for our WebGL blending
        window.style.background = '#000000';

        Log.debug('Web / Created window at $windowX,$windowY - ${window.width}x${window.height} pixels (${config.width}x${config.height}@${windowDpr}x)');

        window.id = app.config.runtime.windowId;
        app.config.runtime.windowParent.appendChild(window);

        observeDevicePixelSize();

        // Make the canvas focusable so it can hold keyboard focus
        // (required when embedded in an iframe, e.g. itch.io)
        window.tabIndex = -1; // focusable via .focus(), without adding a Tab stop
        window.style.outline = 'none'; // but don't show a focus ring around the canvas

        if (config.title != null) {
            js.Browser.document.title = config.title;
        }

        if (!createRenderContext(window)) {
            createRenderContextFailed();
            return;
        }

        postRenderContext(window);

        setupEvents();

    }

    function createRenderContext(window:WindowHandle):Bool {

        var config = app.config.render;

        var attr = applyGLAttributes(config);

        var gl = null;

        if (config.webgl.version != 1) {
            gl = window.getContext('webgl${config.webgl.version}', attr);
            if (gl == null) {
                gl = window.getContext('experimental-webgl${config.webgl.version}', attr);
            }
            if (gl != null) {
                webglVersion = config.webgl.version;
            }
            else {
                // No silent fallback to WebGL 1: shaders written for WebGL 2
                // (`#version 300 es`) would fail later with less clear errors
                Log.error('WebGL ${config.webgl.version} is not available (blocked or unsupported by this browser)');
                return false;
            }
        }

        // WebGL 1 when explicitly requested
        if (gl == null) {
            gl = window.getContextWebGL(attr);
            webglVersion = 1.0;
        }

        clay.opengl.GL.gl = gl;

        Log.debug('GL / context: ${gl != null}');

        return gl != null;

    }

    function createRenderContextFailed() {

        var msg =  'WebGL is required to run this!<br/><br/>';
            msg += 'visit <a style="color:#06b4fb; text-decoration:none;" href="http://get.webgl.org/">get.webgl.com</a> for info<br/>';
            msg += 'and contact the developer of this app';

        var textEl:js.html.Element;
        var overlayEl:js.html.Element;

        textEl = js.Browser.document.createDivElement();
        overlayEl = js.Browser.document.createDivElement();

        textEl.style.marginLeft = 'auto';
        textEl.style.marginRight = 'auto';
        textEl.style.color = '#d3d3d3';
        textEl.style.marginTop = '5em';
        textEl.style.fontSize = '1.4em';
        textEl.style.fontFamily = 'Helvetica, sans-serif';
        textEl.innerHTML = msg;

        overlayEl.style.top = '0';
        overlayEl.style.left = '0';
        overlayEl.style.width = '100%';
        overlayEl.style.height = '100%';
        overlayEl.style.display = 'block';
        overlayEl.style.minWidth = '100%';
        overlayEl.style.minHeight = '100%';
        overlayEl.style.textAlign = 'center';
        overlayEl.style.position = 'absolute';
        overlayEl.style.background = 'rgba(1,1,1,0.90)';

        overlayEl.appendChild(textEl);
        js.Browser.document.body.appendChild(overlayEl);

        throw 'Web / Failed to create render context';

    }

    function applyGLAttributes(config:RenderConfig):js.html.webgl.ContextAttributes {

        var attr:js.html.webgl.ContextAttributes = {
            alpha: config.webgl.alpha,
            antialias: config.webgl.antialias,
            depth: config.webgl.depth,
            stencil: config.webgl.stencil,
            failIfMajorPerformanceCaveat: config.webgl.failIfMajorPerformanceCaveat,
            premultipliedAlpha: config.webgl.premultipliedAlpha,
            preserveDrawingBuffer: config.webgl.preserveDrawingBuffer,
        };

        // Override webgl config based on render config values
        if (config.antialiasing > 0)
            attr.antialias = true;
        else
            attr.antialias = false;

        if (config.depth > 0)
            attr.depth = true;

        if (config.stencil > 0)
            attr.stencil = true;

        return attr;

    }

    function postRenderContext(window:WindowHandle) {

        #if (!clay_no_initial_gl_clear)

        var color = app.config.render.defaultClear;

        GL.clearDepth(1.0);
        GL.clearStencil(0);
        GL.clearColor(color.r, color.g, color.b, color.a);
        GL.clear(GL.COLOR_BUFFER_BIT | GL.DEPTH_BUFFER_BIT | GL.STENCIL_BUFFER_BIT);

        Clay.app.graphics.setup();

        #end

    }

    function setupEvents() {

        // Window events

        js.Browser.document.addEventListener('fullscreenchange', handleFullscreenChange);
        js.Browser.document.addEventListener('fullscreenerror', handleFullscreenError);

        window.addEventListener('mouseenter', handleMouseEnter);
        window.addEventListener('mouseleave', handleMouseLeave);

        // Size changes of the canvas (see updateWindowBounds())
        if (js.Syntax.code("typeof ResizeObserver !== 'undefined'")) {
            final observer:Dynamic = js.Syntax.code("new ResizeObserver({0})", (_) -> windowBoundsDirty = true);
            observer.observe(window);
            windowResizeObserved = true;
        }
        js.Browser.window.addEventListener('resize', _ -> windowBoundsDirty = true);

        js.Browser.document.addEventListener('visibilitychange', handleVisibilityChange);

        // The other windows are drawn by this page: they go with it (a reload included)
        js.Browser.window.addEventListener('pagehide', _ -> destroyChildWindows());
        js.Browser.window.addEventListener('focus', _ -> refreshWindowFocus());
        js.Browser.window.addEventListener('blur', _ -> refreshWindowFocus());

        // System theme (prefers-color-scheme)
        setupSystemTheme();

        // Files dropped on the page (inside Electron)
        setupFileDrop(js.Browser.window, webWindowId, ev -> translateMouseX(ev), ev -> translateMouseY(ev));

        // Key events

        js.Browser.document.addEventListener('keydown',  handleKeyDown);
        js.Browser.document.addEventListener('keyup',    handleKeyUp);
        js.Browser.document.addEventListener('keypress', handleKeyPress);

        // Early tick on input: text committed to an editable element (the hidden textarea
        // used while text editing). These bubble to the document after the listeners of
        // the element.
        if (app.config.runtime.earlyTickOnInput) {
            js.Browser.document.addEventListener('input', handleTextEventForEarlyTick);
            js.Browser.document.addEventListener('compositionstart', handleTextEventForEarlyTick);
            js.Browser.document.addEventListener('compositionend', handleTextEventForEarlyTick);
        }

        loadKeyboardLayout();

        // Mouse events

        window.addEventListener('contextmenu', handleContextMenu);

        var eventsWindow = app.config.runtime.mouseUseBrowserWindowEvents ? js.Browser.window : window;

        eventsWindow.addEventListener('mousedown', handleMouseDown);
        eventsWindow.addEventListener('mouseup', handleMouseUp);
        eventsWindow.addEventListener('mousemove', handleMouseMove);

        // Browsers make `wheel`/`touchstart`/`touchmove` listeners passive by
        // default when attached to the window, which silently disables the
        // conditional `preventDefault()` done in the handlers (used to keep
        // the page from scrolling when the app captures scroll). Explicitly
        // register them as non-passive.
        window.addEventListener('wheel', handleWheel, untyped { passive: false });

        // Touch events

        window.addEventListener('touchstart', handleTouchStart, untyped { passive: false });
        window.addEventListener('touchend', handleTouchEnd);
        window.addEventListener('touchmove', handleTouchMove, untyped { passive: false });
        window.addEventListener('touchcancel', handleTouchCancel);

        // Gamepad events

        js.Browser.window.addEventListener("gamepadconnected",    handleGamepadConnected);
        js.Browser.window.addEventListener("gamepaddisconnected", handleGamepadDisconnected);

        // Keyboard focus

        // Grab keyboard focus on user interaction and around fullscreen/resize changes,
        // so keyboard input works when the game is embedded in an iframe (e.g. itch.io)
        js.Browser.window.addEventListener('pointerdown', _ -> grabKeyboardFocus());
        js.Browser.window.addEventListener('resize',      _ -> grabKeyboardFocus());
        grabKeyboardFocus(); // best-effort on startup (if the browser allows it)

        // Orientation events (TODO)

    }

    function grabKeyboardFocus():Void {

        // Don't steal focus while the user is typing into a DOM element.
        // Concretely: EditText creates a hidden <input> and focuses it to show the
        // virtual keyboard on mobile web (runtime/src/ceramic/EditText.hx); opening
        // that keyboard fires a `resize`, so without this guard we'd close it.
        final active = js.Browser.document.activeElement;
        if (active != null && untyped (active.isContentEditable || active.matches('input, textarea, select'))) {
            return;
        }

        js.Browser.window.focus(); // focus the iframe browsing context
        window.focus();            // focus the canvas

    }

/// Event handlers

    function handleVisibilityChange(_) {

        if (js.Browser.document.hidden) {
            app.emitWindowEvent(HIDDEN, timestamp(), webWindowId, 0, 0);
            app.emitWindowEvent(MINIMIZED, timestamp(), webWindowId, 0, 0);
        }
        else {
            app.emitWindowEvent(SHOWN, timestamp(), webWindowId, 0, 0);
            app.emitWindowEvent(RESTORED, timestamp(), webWindowId, 0, 0);
        }
        refreshWindowFocus();

        // A hidden page gets no animation frame: another window may give them
        if (childWindows.length > 0)
            rescheduleFrame();

    }

    var windowFocused:Bool = true;

    /**
     * The page counts as focused while it is visible and has the browser's
     * focus (`document.hasFocus()`, true while any element of the page, the
     * canvas or a text field, has it). Emits `FOCUS_GAINED` / `FOCUS_LOST`
     * when that changes.
     */
    function refreshWindowFocus():Void {

        final document = js.Browser.document;
        final focused = !document.hidden && document.hasFocus();
        if (focused != windowFocused) {
            windowFocused = focused;
            app.emitWindowEvent(focused ? FOCUS_GAINED : FOCUS_LOST, timestamp(), webWindowId, 0, 0);
        }

    }

    /** Whether the page is visible and has the browser's focus. */
    public function isWindowFocused():Bool {
        return windowFocused;
    }

    /** The browser decides which page has the focus: does nothing. */
    public function activateWindow():Void {}

    /** No application menu bar in a browser: does nothing. */
    public function setMenuBar(menus:Array<clay.MenuItemSpec>):Void {}

    /** No dock menu for a page: does nothing. */
    public function setDockMenu(items:Array<clay.MenuItemSpec>):Void {}

    var systemThemeQuery:Dynamic = null;

    var systemThemeDark:Bool = false;

    function setupSystemTheme():Void {

        final window:Dynamic = js.Browser.window;
        if (window.matchMedia == null) return;
        systemThemeQuery = window.matchMedia('(prefers-color-scheme: dark)');
        if (systemThemeQuery == null) return;
        systemThemeDark = systemThemeQuery.matches == true;
        final listener = (_) -> {
            final dark = systemThemeQuery.matches == true;
            if (dark != systemThemeDark) {
                systemThemeDark = dark;
                app.events.systemThemeChange(dark);
            }
        };
        if (systemThemeQuery.addEventListener != null) {
            systemThemeQuery.addEventListener('change', listener);
        }
        else if (systemThemeQuery.addListener != null) {
            // Older Safari
            systemThemeQuery.addListener(listener);
        }

    }

    /**
     * Whether the browser reports a dark color scheme
     * (`matchMedia('(prefers-color-scheme: dark)')`); `events.systemThemeChange`
     * is called when it changes.
     */
    public function isSystemThemeDark():Bool {
        return systemThemeDark;
    }

    /**
     * True: a page cannot read the system scrollbar preference, and apps
     * drawing their own scrollbars in a canvas show them while scrolling
     * (what GPUI's web platform answers).
     */
    public function autoHideScrollbars():Bool {
        return true;
    }

/// Input handlers

    @:noCompletion
    public function bindCustomElementTouchEvents(el:js.html.Element) {

        el.addEventListener('touchstart', handleTouchStart);
        el.addEventListener('touchend', handleTouchEnd);
        el.addEventListener('touchmove', handleTouchMove);
        el.addEventListener('touchcancel', handleTouchCancel);

    }

    function handleContextMenu(ev:js.html.MouseEvent) {

        if (app.config.runtime.preventDefaultContextMenu) {
            ev.preventDefault();
        }

    }

    /**
     * Emit the release of the right mouse button when an event reports it as no longer held.
     * Needed because some browsers never deliver its `mouseup` (see `rightButtonDown`). Where the
     * release is delivered normally, `buttons` still reports the button as held during a drag, so this
     * changes nothing and the real `mouseup` ends the gesture.
     */
    function syncRightButton(ev:js.html.MouseEvent) {

        if (!rightButtonDown)
            return;

        final buttons:Null<Int> = ev.buttons;
        if (buttons != null && (buttons & 2) == 0) {
            rightButtonDown = false;
            app.input.emitMouseUp(
                translateMouseX(ev),
                translateMouseY(ev),
                2,
                timestamp(),
                webWindowId
            );
        }

    }

    function handleFullscreenChange(ev:js.html.Event) {

        // document.fullscreenElement will point to the element that
        // is in fullscreen mode if there is one. If there isn't one,
        // the value of the property is null.
        var document = js.Browser.document;
        var fullscreenElement = untyped document.fullscreenElement;
        if (fullscreenElement != null) {
            Log.debug('Web / Entering fullscreen (id=${fullscreenElement.id})');
            app.config.window.fullscreen = true;
            app.emitWindowEvent(ENTER_FULLSCREEN, timestamp(), webWindowId, 0, 0);
        }
        else {
            Log.debug('Web / Leaving fullscreen');
            app.config.window.fullscreen = false;
            app.emitWindowEvent(EXIT_FULLSCREEN, timestamp(), webWindowId, 0, 0);
        }

        // Keyboard focus is easily lost when toggling fullscreen, grab it back
        grabKeyboardFocus();

    }

    function handleFullscreenError(ev:js.html.Event) {

        Log.warning('Web / Failed to change fullscreen setting: ' + ev);

    }

    function handleMouseEnter(ev:js.html.MouseEvent) {

        app.emitWindowEvent(ENTER, timestamp(), webWindowId, 0, 0);

    }

    function handleMouseLeave(ev:js.html.MouseEvent) {

        app.emitWindowEvent(LEAVE, timestamp(), webWindowId, 0, 0);

    }

    function handleMouseDown(ev:js.html.MouseEvent) {

        if (skipMouseEvents)
            return;

        refreshWindowBoundsForMouseEvent();

        #if !clay_no_mouse_prevent_default
        ev.preventDefault();
        #end

        if (ev.button == 2) {
            rightButtonDown = true;
        }
        else {
            syncRightButton(ev);
        }

        app.input.emitMouseDown(
            translateMouseX(ev),
            translateMouseY(ev),
            ev.button,
            timestamp(),
            webWindowId
        );

        earlyTick();

    }

    function handleMouseUp(ev:js.html.MouseEvent) {

        if (skipMouseEvents)
            return;

        refreshWindowBoundsForMouseEvent();

        #if !clay_no_mouse_prevent_default
        ev.preventDefault();
        #end

        if (ev.button == 2) {
            rightButtonDown = false;
        }
        else {
            syncRightButton(ev);
        }

        app.input.emitMouseUp(
            translateMouseX(ev),
            translateMouseY(ev),
            ev.button,
            timestamp(),
            webWindowId
        );

        earlyTick();

    }

    function handleMouseMove(ev:js.html.MouseEvent) {

        if (skipMouseEvents)
            return;

        noteEventForEarlyTick();

        refreshWindowBoundsForMouseEvent();

        #if !clay_no_mouse_prevent_default
        ev.preventDefault();
        #end

        syncRightButton(ev);

        var movementX = ev.movementX == null ? 0 : ev.movementX;
        var movementY = ev.movementY == null ? 0 : ev.movementY;
        movementX = Math.floor(movementX * windowDpr);
        movementY = Math.floor(movementY * windowDpr);

        app.input.emitMouseMove(
            translateMouseX(ev),
            translateMouseY(ev),
            movementX,
            movementY,
            timestamp(),
            webWindowId
        );

    }

    /** Frame aligned smooth scrolling (`config.runtime.wheelResampling`), created on first use. */
    var wheelResampler:clay.WheelResampler = null;

    // Fractional wheel remainder carried between events (see emitWheel)
    var wheelAccX:Float = 0;
    var wheelAccY:Float = 0;

    function handleWheel(ev:js.html.WheelEvent) {

        if (app.config.runtime.preventDefaultMouseWheel) {
            ev.preventDefault();
        }

        if (skipMouseEvents)
            return;

        noteEventForEarlyTick();

        syncRightButton(ev);

        wheelWindowId = webWindowId;

        // Smooth scrolling (pixels) on the beat of the frames when the browser delivers it
        // unevenly (see sampleWheel())
        if (ev.deltaMode == 0 && (app.config.runtime.wheelResampling || wheelResampler != null)) {
            if (wheelResampler == null)
                wheelResampler = new clay.WheelResampler();
            if (app.config.runtime.wheelResampling || wheelResampler.active) {
                final arrival = timestamp();
                var time = ev.timeStamp / 1000.0 - timestampStart;
                // Event times share the clock of performance.now() in current browsers; anything
                // else is replaced by the time of arrival
                if (!(time <= arrival + 0.05 && time >= arrival - 1.0))
                    time = arrival;
                if (wheelResampler.add(time, arrival, ev.deltaX, ev.deltaY))
                    return;
            }
        }

        emitWheel(ev.deltaX, ev.deltaY, ev.deltaMode == 1 ? 1 : 0);

    }

    /**
     * Resampled smooth scrolling of this frame (see `clay.WheelResampler`), emitted before the
     * tick so that it is handled in this frame's update like the events that came directly.
     */
    function sampleWheel(frameTime:Float) {

        // The time of the animation frame is not always on the clock of the events: Electron
        // gives a time ahead of performance.now(), which would sample events not received yet
        var now = timestamp();
        if (frameTime > now)
            frameTime = now;

        var period = frameIntervalCount > 0 ? refreshPeriod() * frameDivider : 1.0 / 60.0;
        if (wheelResampler.sample(frameTime, period))
            emitWheel(wheelResampler.stepX, wheelResampler.stepY, 0);

    }

    function emitWheel(deltaX:Float, deltaY:Float, unit:Int) {

        // Raw scroll deltas: the browser's pixels (deltaMode 0, and 2 which
        // GPUI's web platform treats as pixels too) or lines (deltaMode 1)
        app.input.emitMouseScroll(deltaX, deltaY, unit, timestamp(), wheelWindowId);

        final wheelFactor = 0.1; // Try to have consistent behavior between web and native platforms

        #if !clay_no_wheel_round
        // Rounding each event in isolation DISCARDS small deltas entirely: on
        // macOS every device (trackpad AND notched mice, through the system's
        // smooth scrolling) delivers continuous pixel deltas of just a few
        // units, so `round(delta * 0.1)` was 0 almost every time and the wheel
        // looked dead. Accumulate and emit the integer part, carrying the
        // fractional remainder to the next event: same integer-only output as
        // before, but nothing is ever lost.
        wheelAccX += deltaX * wheelFactor;
        wheelAccY += deltaY * wheelFactor;
        final wheelX = Math.round(wheelAccX);
        final wheelY = Math.round(wheelAccY);
        wheelAccX -= wheelX;
        wheelAccY -= wheelY;
        if (wheelX != 0 || wheelY != 0) {
            app.input.emitMouseWheel(wheelX, wheelY, timestamp(), wheelWindowId);
        }
        #else
        app.input.emitMouseWheel(
            deltaX * wheelFactor,
            deltaY * wheelFactor,
            timestamp(),
            wheelWindowId
        );
        #end

    }

    function handleTouchStart(ev:js.html.TouchEvent) {

        if (app.config.runtime.preventDefaultTouches) {
            ev.preventDefault();
        }

        var bound = window.getBoundingClientRect();
        for (touch in ev.changedTouches) {

            var x:Float = (touch.clientX - bound.left);
            var y:Float = (touch.clientY - bound.top);
            x = x / bound.width;
            y = y / bound.height;

            var touchInfo = touches.get(touch.identifier);
            if (touchInfo == null) {
                touchInfo = { x: x, y: y};
                touches.set(touch.identifier, touchInfo);
            }
            else {
                touchInfo.x = x;
                touchInfo.y = y;
            }

            app.input.emitTouchDown(
                x,
                y,
                0,
                0,
                touch.identifier,
                timestamp()
            );

        }

        earlyTick();

    }

    function handleTouchEnd(ev:js.html.TouchEvent) {

        if (app.config.runtime.preventDefaultTouches) {
            ev.preventDefault();
        }

        var bound = window.getBoundingClientRect();
        for (touch in ev.changedTouches) {

            var x:Float = touch.clientX - bound.left;
            var y:Float = touch.clientY - bound.top;
            x = x / bound.width;
            y = y / bound.height;

            var touchInfo = touches.get(touch.identifier);
            if (touchInfo == null) {
                touchInfo = { x: x, y: y};
                touches.set(touch.identifier, touchInfo);
            }

            app.input.emitTouchUp(
                x,
                y,
                x - touchInfo.x,
                y - touchInfo.y,
                touch.identifier,
                timestamp()
            );

            touchInfo.x = x;
            touchInfo.y = y;

        }

        earlyTick();

    }

    /**
     * The browser took over the touches (native scrolling, a system gesture):
     * no `touchend` follows for them.
     */
    function handleTouchCancel(ev:js.html.TouchEvent) {

        noteEventForEarlyTick();

        var bound = window.getBoundingClientRect();
        for (touch in ev.changedTouches) {

            var x:Float = touch.clientX - bound.left;
            var y:Float = touch.clientY - bound.top;
            x = x / bound.width;
            y = y / bound.height;

            var touchInfo = touches.get(touch.identifier);
            if (touchInfo == null) {
                touchInfo = { x: x, y: y};
                touches.set(touch.identifier, touchInfo);
            }

            app.input.emitTouchCancel(
                x,
                y,
                x - touchInfo.x,
                y - touchInfo.y,
                touch.identifier,
                timestamp()
            );

            touchInfo.x = x;
            touchInfo.y = y;

        }

    }

    function handleTouchMove(ev:js.html.TouchEvent) {

        noteEventForEarlyTick();

        if (app.config.runtime.preventDefaultTouches) {
            ev.preventDefault();
        }

        var bound = window.getBoundingClientRect();
        for (touch in ev.changedTouches) {

            var x:Float = touch.clientX - bound.left;
            var y:Float = touch.clientY - bound.top;
            x = x / bound.width;
            y = y / bound.height;

            var touchInfo = touches.get(touch.identifier);
            if (touchInfo == null) {
                touchInfo = { x: x, y: y};
                touches.set(touch.identifier, touchInfo);
            }

            app.input.emitTouchMove(
                x,
                y,
                x - touchInfo.x,
                y - touchInfo.y,
                touch.identifier,
                timestamp()
            );

            touchInfo.x = x;
            touchInfo.y = y;

        }

    }

    function clearPendingKeyUps() {

        while (pendingKeyUps.length > 0) {
            var info = pendingKeyUps.shift();

            if (keyDownStates.get(info.keyCode) == true) {
                keyDownStates.set(info.keyCode, false);
                app.input.emitKeyUp(
                    info.keyCode,
                    info.scanCode,
                    info.repeat,
                    info.modState,
                    timestamp(),
                    info.windowId
                );
            }
        }

    }

    function handleKeyDown(ev:js.html.KeyboardEvent) {

        if (skipKeyboardEvents)
            return;

        var keyCode = convertKeyCode(ev.keyCode);
        var scanCode = convertScanCode(ev.code, keyCode);
        var modState = modStateFromEvent(ev);

        // What this physical key produces with the current layout, from the key itself
        if (ev.code != null && keyCode != 0 && scanCode != 0) {
            pressedLayoutKeyCodes.set(scanCode, keyCode);
        }

        if (!modState.none) {
            switch keyCode {
                case LCTRL | RCTRL | LMETA | RMETA | LSHIFT | RSHIFT | LALT | RALT:
                default:
                    if (modState.lctrl || modState.rctrl || modState.lalt || modState.ralt || modState.lmeta || modState.rmeta) {
                        // On web (and apparently specifically on mac), keyUp events are not fired by
                        // the browser if a modifier key is pressed. So in that case, we trigger a fake
                        // keyUp event in the next frame of the keys pressed with a modifier key to
                        // try to keep a consistent behaviour with other targets
                        pendingKeyUps.push({
                            keyCode: keyCode,
                            scanCode: scanCode,
                            repeat: ev.repeat,
                            modState: modState,
                            windowId: eventWindowId()
                        });
                    }
            }
        }

        if (app.config.runtime.preventDefaultKeys.indexOf(keyCode) != -1) {
            ev.preventDefault();
        }

        keyDownStates.set(keyCode, true);

        currentKeyEvent = ev;
        app.input.emitKeyDown(
            keyCode,
            scanCode,
            ev.repeat,
            modState,
            timestamp(),
            eventWindowId()
        );
        currentKeyEvent = null;

        if (app.config.runtime.earlyTickOnInput) {
            // A key that produces text is handled with its text event (keypress, input)
            if (keyDownExpectsText(ev))
                noteEventForEarlyTick();
            else
                earlyTick();
        }

    }

    function handleKeyUp(ev:js.html.KeyboardEvent) {

        if (skipKeyboardEvents)
            return;

        var keyCode = convertKeyCode(ev.keyCode);
        var scanCode = convertScanCode(ev.code, keyCode);
        var modState = modStateFromEvent(ev);

        if (app.config.runtime.preventDefaultKeys.indexOf(keyCode) != -1) {
            ev.preventDefault();
        }

        if (keyDownStates.get(keyCode) == true) {
            keyDownStates.set(keyCode, false);
            currentKeyEvent = ev;
            app.input.emitKeyUp(
                keyCode,
                scanCode,
                ev.repeat,
                modState,
                timestamp(),
                eventWindowId()
            );
            currentKeyEvent = null;

            earlyTick();
        }

    }

    function handleKeyPress(ev:js.html.KeyboardEvent) {

        if (skipKeyboardEvents)
            return;

        if (ev.which != 0 && ev.keyCode != KeyCode.BACKSPACE && ev.keyCode != KeyCode.ENTER) {

            var text = String.fromCharCode(ev.charCode);

            app.input.emitText(
                text, 0, text.length,
                INPUT,
                timestamp(),
                eventWindowId()
            );

        }

        if (app.config.runtime.earlyTickOnInput) {
            // With an editable element focused, the text comes with the `input` event that follows
            if (ev.defaultPrevented || !editableHasFocus())
                earlyTick();
            else
                noteEventForEarlyTick();
        }

    }

    function handleGamepadConnected(ev:js.html.GamepadEvent) {

        Log.debug('Gamepad connected at index ${ev.gamepad.index}: ${ev.gamepad.id}. ${ev.gamepad.buttons.length} buttons, ${ev.gamepad.axes.length} axes');

        initGamepadCacheIfNeeded(ev.gamepad);

        app.input.emitGamepadDevice(
            ev.gamepad.index,
            ev.gamepad.id,
            DEVICE_ADDED,
            timestamp()
        );

    }

    function handleGamepadDisconnected(ev:js.html.GamepadEvent) {

        Log.debug('Gamepad disconnected at index ${ev.gamepad.index}: ${ev.gamepad.id}');

        deleteGamepadCache(ev.gamepad);

        app.input.emitGamepadDevice(
            ev.gamepad.index,
            ev.gamepad.id,
            DEVICE_REMOVED,
            timestamp()
        );

    }

    /** This takes a *DOM* keycode and returns a clay KeyCode value */
    function convertKeyCode(domKeyCode:Int):KeyCode {

        // This converts the uppercase into lower case,
        // since those are fixed values it doesn't need to be checked
        if (domKeyCode >= 65 && domKeyCode <= 90) {
            return domKeyCode + 32;
        }

        // This will pass back the same value if unmapped
        return DOMKeys.domKeyToKeyCode(domKeyCode);

    }

    /** This taks a KeyboardEvent.code value and returns a clay ScanCode value */
    function convertScanCode(rawCode:String, keyCode:KeyCode):ScanCode {

        if (rawCode == null)
            return KeyCode.toScanCode(keyCode);

        return switch rawCode {
            default: KeyCode.toScanCode(keyCode);
            case 'Escape': ScanCode.ESCAPE;
            case 'Digit1': ScanCode.KEY_1;
            case 'Digit2': ScanCode.KEY_2;
            case 'Digit3': ScanCode.KEY_3;
            case 'Digit4': ScanCode.KEY_4;
            case 'Digit5': ScanCode.KEY_5;
            case 'Digit6': ScanCode.KEY_6;
            case 'Digit7': ScanCode.KEY_7;
            case 'Digit8': ScanCode.KEY_8;
            case 'Digit9': ScanCode.KEY_9;
            case 'Digit0': ScanCode.KEY_0;
            case 'Minus': ScanCode.MINUS;
            case 'Equal': ScanCode.EQUALS;
            case 'Backspace': ScanCode.BACKSPACE;
            case 'Tab': ScanCode.TAB;
            case 'KeyA': ScanCode.KEY_A;
            case 'KeyB': ScanCode.KEY_B;
            case 'KeyC': ScanCode.KEY_C;
            case 'KeyD': ScanCode.KEY_D;
            case 'KeyE': ScanCode.KEY_E;
            case 'KeyF': ScanCode.KEY_F;
            case 'KeyG': ScanCode.KEY_G;
            case 'KeyH': ScanCode.KEY_H;
            case 'KeyI': ScanCode.KEY_I;
            case 'KeyJ': ScanCode.KEY_J;
            case 'KeyK': ScanCode.KEY_K;
            case 'KeyL': ScanCode.KEY_L;
            case 'KeyM': ScanCode.KEY_M;
            case 'KeyN': ScanCode.KEY_N;
            case 'KeyO': ScanCode.KEY_O;
            case 'KeyP': ScanCode.KEY_P;
            case 'KeyQ': ScanCode.KEY_Q;
            case 'KeyR': ScanCode.KEY_R;
            case 'KeyS': ScanCode.KEY_S;
            case 'KeyT': ScanCode.KEY_T;
            case 'KeyU': ScanCode.KEY_U;
            case 'KeyV': ScanCode.KEY_V;
            case 'KeyW': ScanCode.KEY_W;
            case 'KeyX': ScanCode.KEY_X;
            case 'KeyY': ScanCode.KEY_Y;
            case 'KeyZ': ScanCode.KEY_Z;
            case 'BracketLeft': ScanCode.LEFTBRACKET;
            case 'BracketRight': ScanCode.RIGHTBRACKET;
            case 'Enter': ScanCode.ENTER;
            case 'ControlLeft': ScanCode.LCTRL;
            case 'ControlRight': ScanCode.RCTRL;
            case 'Semicolon': ScanCode.SEMICOLON;
            case 'Quote': ScanCode.APOSTROPHE;
            case 'Backquote': ScanCode.GRAVE;
            case 'ShiftLeft': ScanCode.LSHIFT;
            case 'ShiftRight': ScanCode.RSHIFT;
            case 'Backslash': ScanCode.BACKSLASH;
            case 'Comma': ScanCode.COMMA;
            case 'Period': ScanCode.PERIOD;
            case 'Slash': ScanCode.SLASH;
            case 'AltLeft': ScanCode.LALT;
            case 'AltRight': ScanCode.RALT;
            case 'Space': ScanCode.SPACE;
            case 'CapsLock': ScanCode.CAPSLOCK;
            case 'F1': ScanCode.F1;
            case 'F2': ScanCode.F2;
            case 'F3': ScanCode.F3;
            case 'F4': ScanCode.F4;
            case 'F5': ScanCode.F5;
            case 'F6': ScanCode.F6;
            case 'F7': ScanCode.F7;
            case 'F8': ScanCode.F8;
            case 'F9': ScanCode.F9;
            case 'F10': ScanCode.F10;
            case 'F11': ScanCode.F11;
            case 'F12': ScanCode.F12;
            case 'Pause': ScanCode.PAUSE;
            case 'ScrollLock': ScanCode.SCROLLLOCK;
            case 'Numpad0': ScanCode.KP_0;
            case 'Numpad1': ScanCode.KP_1;
            case 'Numpad2': ScanCode.KP_2;
            case 'Numpad3': ScanCode.KP_3;
            case 'Numpad4': ScanCode.KP_4;
            case 'Numpad5': ScanCode.KP_5;
            case 'Numpad6': ScanCode.KP_6;
            case 'Numpad7': ScanCode.KP_7;
            case 'Numpad8': ScanCode.KP_8;
            case 'Numpad9': ScanCode.KP_9;
            case 'NumpadMultiply': ScanCode.KP_MULTIPLY;
            case 'NumpadSubtract': ScanCode.KP_MINUS;
            case 'NumpadAdd': ScanCode.KP_PLUS;
            case 'NumpadDecimal': ScanCode.KP_DECIMAL;
            case 'NumpadEqual': ScanCode.KP_EQUALS;
            case 'NumpadComma': ScanCode.KP_COMMA;
            case 'NumpadEnter': ScanCode.KP_ENTER;
            case 'NumpadDivide': ScanCode.KP_DIVIDE;
            case 'PrintScreen': ScanCode.PRINTSCREEN;
            case 'IntlBackslash': ScanCode.NONUSBACKSLASH;
            case 'Lang1' | 'KanaMode': ScanCode.LANG1;
            case 'Lang2': ScanCode.LANG2;
            case 'Lang3': ScanCode.LANG3;
            case 'Lang4': ScanCode.LANG4;
            case 'Lang5': ScanCode.LANG5;
            case 'Lang6': ScanCode.LANG6;
            case 'Lang7': ScanCode.LANG7;
            case 'Lang8': ScanCode.LANG8;
            case 'Lang9': ScanCode.LANG9;
            case 'MediaTrackNext': ScanCode.AUDIONEXT;
            case 'MediaTrackPrevious': ScanCode.AUDIOPREV;
            case 'MediaPlayPause': ScanCode.AUDIOPLAY;
            case 'MediaStop': ScanCode.AUDIOSTOP;
            case 'AudioVolumeMute': ScanCode.AUDIOMUTE;
            case 'LaunchApp1': ScanCode.APP1;
            case 'LaunchApp2': ScanCode.APP2;
            case 'VolumeDown' | 'AudioVolumeDown': ScanCode.VOLUMEDOWN;
            case 'VolumeUp' | 'AudioVolumeUp': ScanCode.VOLUMEUP;
            case 'NumLock': ScanCode.NUMLOCKCLEAR;
            case 'Home': ScanCode.HOME;
            case 'ArrowUp': ScanCode.UP;
            case 'ArrowDown': ScanCode.DOWN;
            case 'ArrowRight': ScanCode.RIGHT;
            case 'ArrowLeft': ScanCode.LEFT;
            case 'End': ScanCode.END;
            case 'PageUp': ScanCode.PAGEUP;
            case 'PageDown': ScanCode.PAGEDOWN;
            case 'Insert' | 'Help': ScanCode.INSERT;
            case 'Delete': ScanCode.DELETE;
            case 'OSLeft' | 'MetaLeft': ScanCode.LMETA;
            case 'OSRight' | 'MetaRight': ScanCode.RMETA;
            case 'ContextMenu': ScanCode.MENU;
            case 'Power': ScanCode.POWER;
            case 'BrowserHome': ScanCode.AC_HOME;
            case 'BrowserSearch': ScanCode.AC_SEARCH;
            case 'BrowserFavorites': ScanCode.AC_BOOKMARKS;
            case 'BrowserRefresh': ScanCode.AC_REFRESH;
            case 'BrowserStop': ScanCode.AC_STOP;
            case 'BrowserForward': ScanCode.AC_FORWARD;
            case 'BrowserBack': ScanCode.AC_BACK;
            case 'Cancel': ScanCode.CANCEL;
            case 'LaunchMail': ScanCode.MAIL;
            case 'MediaSelect': ScanCode.MEDIASELECT;
        }

    }

    function modStateFromEvent(keyEvent:js.html.KeyboardEvent):ModState {

        var none:Bool =
            !keyEvent.altKey &&
            !keyEvent.ctrlKey &&
            !keyEvent.metaKey &&
            !keyEvent.shiftKey;

        app.input.modState.none    = none;
        app.input.modState.lshift  = keyEvent.shiftKey;
        app.input.modState.rshift  = keyEvent.shiftKey;
        app.input.modState.lctrl   = keyEvent.ctrlKey;
        app.input.modState.rctrl   = keyEvent.ctrlKey;
        app.input.modState.lalt    = keyEvent.altKey;
        app.input.modState.ralt    = keyEvent.altKey;
        app.input.modState.lmeta   = keyEvent.metaKey;
        app.input.modState.rmeta   = keyEvent.metaKey;
        app.input.modState.num     = keyEvent.getModifierState('NumLock');
        app.input.modState.caps    = keyEvent.getModifierState('CapsLock');
        app.input.modState.mode    = false;                // Unsupported
        app.input.modState.ctrl    = keyEvent.ctrlKey;
        app.input.modState.shift   = keyEvent.shiftKey;
        app.input.modState.alt     = keyEvent.altKey;
        app.input.modState.meta    = keyEvent.metaKey;

        return app.input.modState;

    }

/// Window helpers

    inline function getWindowX(bounds:js.html.DOMRect) {
        return Math.round(bounds.left + js.Browser.window.pageXOffset - js.Browser.document.body.clientTop);
    }

    inline function getWindowY(bounds:js.html.DOMRect) {
        return Math.round(bounds.top + js.Browser.window.pageYOffset - js.Browser.document.body.clientLeft);
    }

    inline function translateMouseX(ev:js.html.MouseEvent) {
        return Math.floor(windowDpr * (ev.pageX - windowX));
    }

    inline function translateMouseY(ev:js.html.MouseEvent) {
        return Math.floor(windowDpr * (ev.pageY - windowY));
    }

    /**
     * Makes the next frame read the bounds of the canvas again: to call after
     * changing its size or position from outside clay (the observers would
     * only report it once the browser lays the page out).
     */
    public function invalidateWindowBounds():Void {

        windowBoundsDirty = true;

    }

    /**
     * Mouse events are placed with the last bounds read: read them again when
     * the current frame did not (`updateWindowBounds()` in `loop()`).
     */
    inline function refreshWindowBoundsForMouseEvent() {

        if (framesSinceBoundsCheck > 0 && app.ready)
            updateWindowBounds();

    }

    function updateWindowBounds() {

        windowBoundsDirty = !windowResizeObserved;
        framesSinceBoundsCheck = 0;

        var dpr = windowDpr;
        windowDpr = windowDevicePixelRatio();

        var bounds = window.getBoundingClientRect();

        var x = getWindowX(bounds);
        var y = getWindowY(bounds);
        var w = Math.round(bounds.width);
        var h = Math.round(bounds.height);

        if (x != windowX || y != windowY) {
            windowX = x;
            windowY = y;
            app.emitWindowEvent(MOVED, timestamp(), webWindowId, windowX, windowY);
        }

        // The canvas must have exactly as many pixels as its box covers on screen,
        // otherwise the browser rescales the whole canvas when displaying it.
        // Prefer the exact size reported by the browser when it matches the box
        // just read (it lags behind a resize or a change of device pixel ratio:
        // the observer marks the bounds dirty once it catches up), otherwise
        // compute it from the (non rounded) css size of the box.
        var pixelWidth = ScreenMetrics.canvasPixelSize(devicePixelWidth, bounds.width, windowDpr);
        var pixelHeight = ScreenMetrics.canvasPixelSize(devicePixelHeight, bounds.height, windowDpr);

        if (w != windowW || h != windowH || dpr != windowDpr || pixelWidth != windowWidth() || pixelHeight != windowHeight()) {
            windowW = w;
            windowH = h;
            if (childWindows.length == 0 && !canvasEnlarged) {
                window.width = pixelWidth;
                window.height = pixelHeight;
            }
            else {
                // The canvas also holds what is drawn for the other windows
                mainPixelWidth = pixelWidth;
                mainPixelHeight = pixelHeight;
                updateCanvasBacking();
            }
            app.emitWindowEvent(SIZE_CHANGED, timestamp(), webWindowId, pixelWidth, pixelHeight);
        }

    }

    function observeDevicePixelSize():Void {

        // Exact size of the canvas in device pixels, when supported (not on Safari)
        try {
            var observer:Dynamic = js.Syntax.code('new ResizeObserver({0})', (entries:Array<Dynamic>) -> {
                for (entry in entries) {
                    var sizes:Array<Dynamic> = entry.devicePixelContentBoxSize;
                    if (sizes != null && sizes.length > 0) {
                        devicePixelWidth = Math.round(sizes[0].inlineSize);
                        devicePixelHeight = Math.round(sizes[0].blockSize);
                        windowBoundsDirty = true;
                    }
                }
            });
            observer.observe(window, { box: 'device-pixel-content-box' });
        }
        catch (e:Dynamic) {
            devicePixelWidth = -1;
            devicePixelHeight = -1;
        }

    }

/// Gamepads

    function initGamepads() {

        var list = getGamepadList();

        if (list != null) {
            gamepadsSupported = true;

            gamepadButtonCache = [];
            gamepadAxisCache = [];
            for (gamepad in list) {
                if (gamepad != null) {
                    initGamepadCacheIfNeeded(gamepad);
                }
            }
        }
        else {
            Log.warning("Gamepads are not supported in this browser :(");
        }

    }

    function getGamepadList():Array<js.html.Gamepad> {

        if (js.Browser.navigator.getGamepads != null) {
            return js.Browser.navigator.getGamepads();
        }

        if (untyped js.Browser.navigator.webkitGetGamepads != null) {
            return untyped js.Browser.navigator.webkitGetGamepads();
        }

        return null;

    }

    inline function initGamepadCacheIfNeeded(gamepad:js.html.Gamepad) {

        if (gamepadButtonCache[gamepad.index] == null) {

            gamepadButtonCache[gamepad.index] = [];
            for (i in 0...gamepad.buttons.length) {
                gamepadButtonCache[gamepad.index].push(0);
            }

            gamepadAxisCache[gamepad.index] = [];
            for (i in 0...gamepad.axes.length) {
                gamepadAxisCache[gamepad.index].push(0);
            }
        }

    }

    inline function deleteGamepadCache(gamepad:js.html.Gamepad) {

        gamepadButtonCache[gamepad.index] = null;
        gamepadAxisCache[gamepad.index] = null;

    }

    function pollGamepads() {

        var list = getGamepadList();

        if (list != null) {

            var len = list.length;
            var index = 0;

            while (index < len) {

                var gamepad = list[index];
                if (gamepad == null) {
                    index++;
                    continue;
                }

                initGamepadCacheIfNeeded(gamepad);

                var axisCache = gamepadAxisCache[gamepad.index];
                for (axisIndex in 0...gamepad.axes.length) {

                    var axis = gamepad.axes[axisIndex];
                    if (axis != axisCache[axisIndex]) {
                        axisCache[axisIndex] = axis;
                        app.input.emitGamepadAxis(
                            gamepad.index,
                            axisIndex,
                            axis,
                            timestamp()
                        );
                    }
                }

                var buttonCache = gamepadButtonCache[gamepad.index];
                for (buttonIndex in 0...gamepad.buttons.length) {

                    var button = gamepad.buttons[buttonIndex];

                    if (button.value != buttonCache[buttonIndex]) {
                        buttonCache[buttonIndex] = button.value;

                        if (button.pressed) {
                            app.input.emitGamepadDown(
                                gamepad.index,
                                buttonIndex,
                                button.value,
                                timestamp()
                            );
                        }
                        else {
                            app.input.emitGamepadUp(
                                gamepad.index,
                                buttonIndex,
                                button.value,
                                timestamp()
                            );
                        }
                    }
                }

                index++;
            }

        }

    }

/// Public API

    override function windowDevicePixelRatio():Float {

        return js.Browser.window.devicePixelRatio == null ? 1.0 : js.Browser.window.devicePixelRatio;

    }

    override inline public function windowWidth():Int {

        // With other windows open the canvas is larger than the main window (see `updateCanvasBacking()`)
        return canvasEnlarged ? mainPixelWidth : window.width;

    }

    override inline public function windowHeight():Int {

        return canvasEnlarged ? mainPixelHeight : window.height;

    }

    public function setWindowFullscreen(fullscreen:Bool):Bool {

        if (fullscreen) {
            window.requestFullscreen();
        }
        else {
            js.Browser.document.exitFullscreen();
        }

        return true;

    }

    public function setWindowTitle(title:String):Void {

        app.config.window.title = title;

        js.Browser.document.title = title;

    }

    /** Not available in a browser: does nothing. */
    public function minimizeWindow():Void {}

    /** Not available in a browser: does nothing. */
    public function maximizeWindow():Void {}

    /** Not available in a browser: does nothing. */
    public function restoreWindow():Void {}

    /** A browser page is never a maximized window. */
    public function isWindowMaximized():Bool {
        return false;
    }

    /** Not available in a browser: does nothing and returns `false`. */
    public function setWindowSize(width:Int, height:Int):Bool {
        return false;
    }

    /** Not available in a browser: does nothing. */
    public function showWindowMenu(x:Float, y:Float):Void {}

    /** Not available in a browser: does nothing. */
    public function setWindowHitRegions(regions:Array<Float>):Void {}

    /** A page does not know where its window is: 0. */
    public function windowPositionX():Int {
        return 0;
    }

    /** A page does not know where its window is: 0. */
    public function windowPositionY():Int {
        return 0;
    }

    /** Not available in a browser: does nothing and returns `false`. */
    public function setWindowPosition(x:Int, y:Int):Bool {
        return false;
    }

    /** Not available in a browser: returns `false`. */
    public function windowDisplayUsableBounds(result:Array<Int>):Bool {
        return false;
    }

    /** Not available in a browser: 1. */
    public function windowDesktopScale():Float {
        return 1.0;
    }

    /** Not available in a browser: does nothing. */
    public function setWindowMinimumSize(width:Int, height:Int):Void {}

    /** A page is never created hidden: does nothing. */
    public function showWindowAfterNextFrame():Void {}

    /** A page is never created hidden: does nothing. */
    public function showWindow():Void {}

    /** Not available in a browser: does nothing. */
    public function setWindowTitleBarStyle(style:Int, buttonsX:Float, buttonsY:Float):Void {}

    /** Not available in a browser: an empty string. */
    public function windowTitleBarDescribe():String {
        return '';
    }

    /** Not available in a browser: an empty string. */
    public function windowTitleBarCanMoveAt(x:Int, y:Int):String {
        return '';
    }

    /** Not available in a browser: does nothing. */
    public function setWindowBorderless(borderless:Bool):Void {}

    /**
     * Preferred languages of the user as BCP 47 tags, most wanted first
     * (`navigator.languages`, else `navigator.language`).
     */
    public function preferredLocales():Array<String> {

        final result:Array<String> = [];
        final nav:Dynamic = js.Syntax.code("(typeof navigator !== 'undefined') ? navigator : null");
        if (nav != null) {
            final languages:Array<Dynamic> = nav.languages;
            if (languages != null) {
                for (i in 0...languages.length) {
                    final tag:Dynamic = languages[i];
                    if (tag != null && tag != '') result.push(Std.string(tag));
                }
            }
            if (result.length == 0 && nav.language != null && nav.language != '') {
                result.push(Std.string(nav.language));
            }
        }
        return result;

    }

    /**
     * Key codes of the physical keys with the current layout, as reported by the browser
     * keyboard layout map (`navigator.keyboard.getLayoutMap()`, Chromium and Electron).
     */
    var layoutKeyCodes:Map<Int,Int> = new Map();

    /**
     * Key codes of the physical keys with the current layout, learned from key presses
     * (always right, but only known for keys pressed at least once).
     */
    var pressedLayoutKeyCodes:Map<Int,Int> = new Map();

    function loadKeyboardLayout():Void {

        var keyboard:Dynamic = untyped js.Browser.navigator.keyboard;
        if (keyboard == null || keyboard.getLayoutMap == null) return;

        var load = function() {
            try {
                (keyboard.getLayoutMap():js.lib.Promise<Dynamic>).then(function(layoutMap:Dynamic) {
                    var keyCodes = new Map<Int,Int>();
                    layoutMap.forEach(function(key:String, code:String) {
                        if (key == null || key.length != 1) return;
                        var scanCode = convertScanCode(code, 0);
                        if (scanCode == 0) return;
                        keyCodes.set(scanCode, key.toLowerCase().charCodeAt(0));
                    });
                    layoutKeyCodes = keyCodes;
                    // A layout change makes the keys learned from presses outdated
                    pressedLayoutKeyCodes = new Map();
                });
            }
            catch (e:Dynamic) {}
        };

        load();
        if (keyboard.addEventListener != null) {
            keyboard.addEventListener('layoutchange', load);
        }

    }

    /**
     * Key code produced by the physical key `scanCode` with the current keyboard
     * layout (the letter printed on that key), or 0 if unknown.
     */
    public function keyCodeForScanCode(scanCode:Int):Int {

        if (pressedLayoutKeyCodes.exists(scanCode)) return pressedLayoutKeyCodes.get(scanCode);
        if (layoutKeyCodes.exists(scanCode)) return layoutKeyCodes.get(scanCode);
        return 0;

    }

    public function setCursorVisible(visible:Bool):Void {

        js.Browser.document.body.style.cursor = visible ? '' : 'none';

    }

    inline function clamp(n:Float) return Math.max(0, Math.min(n, 1));

    public function startGamepadRumble(gamepadId:Int, lowFrequency:Float, highFrequency:Float, duration:Float) {

        var list = getGamepadList();
        var gamepad = list[gamepadId];
        if (gamepad == null) return;

        var vibrationActuator = untyped gamepad.vibrationActuator;
        if (vibrationActuator == null) return;

        vibrationActuator.playEffect('dual-rumble', {
            duration: duration * 1000,
            weakMagnitude: clamp(lowFrequency),
            strongMagnitude: clamp(highFrequency),
        });

    }

    public function stopGamepadRumble(gamepadId:Int) {

        var list = getGamepadList();
        var gamepad = list[gamepadId];
        if (gamepad == null) return;

        var vibrationActuator = untyped gamepad.vibrationActuator;
        if (vibrationActuator == null) return;
        vibrationActuator.playEffect('dual-rumble', {
            duration: 1,
            weakMagnitude: 0,
            strongMagnitude: 0,
        });

    }

    public function getGamepadName(index:Int):String {

        var list = getGamepadList();
        if (list != null) {
            for (gamepad in list) {
                if (gamepad != null && gamepad.index == index) {
                    return gamepad.id;
                }
            }
        }

        return null;

    }

/// More windows than the main one
//
// Another window is a window of the browser opened by the page with
// `window.open('about:blank')`: it is in the same process and the same
// JavaScript heap as the page, which gets its events and draws in it. This
// needs a host that lets such a window open and gives it its place, its
// frame and so on (`windowHost`): the Ceramic runner in Electron. Without
// one (a page in a browser) there is only the main window.
//
// There is one WebGL context, the one of the canvas of the main window.
// The other windows hold a plain canvas with a 2D context. While other
// windows are open, the canvas of the main window is given more pixels
// than the main window has: the area above the one of the main window
// (`windowDrawOriginYOf()`) is where what is for another window is drawn,
// and it is copied to the canvas of that window when another window is made
// current or when the frame ends (in the same task: the drawing buffer is
// not kept after it). The main window can be drawn at any time of the frame.
// The canvas element keeps its box in the page: it only shows the bottom
// left part of its pixels, the main window (CSS `object-view-box`), so that
// whatever reads the place or the size of the canvas in the page still gets
// the main window. With no other window open, the canvas is as it always was.

    /** `require('electron').webUtils` when the page runs inside Electron, looked for once. */
    var electronWebUtils:Dynamic = null;

    var electronWebUtilsResolved:Bool = false;

    /**
     * Files dropped on a window of the page are given to the app with their
     * paths (`events.filesDropped`), which only Electron tells: in a browser
     * nothing is listened to, and a drop does what it did.
     *
     * While files are dragged over the window, the app is told when they
     * enter it (`events.filesDragEnter`, with their count when the browser
     * gives it during the drag, -1 otherwise), where they move
     * (`events.filesDragMove`) and when they leave (`events.filesDragLeave`);
     * a drop is told with its position (`events.filesDroppedAt`) before
     * `events.filesDropped`. `x` and `y` give the position of an event in
     * pixels, as for the mouse events of the window.
     */
    function setupFileDrop(win:js.html.Window, windowId:Int, x:(ev:js.html.MouseEvent) -> Int, y:(ev:js.html.MouseEvent) -> Int):Void {

        if (!electronWebUtilsResolved) {
            electronWebUtilsResolved = true;
            if (js.Browser.navigator.userAgent.toLowerCase().indexOf(' electron/') != -1) {
                try {
                    var found:Dynamic = js.Syntax.code("require('electron').webUtils");
                    if (found != null && found.getPathForFile != null)
                        electronWebUtils = found;
                }
                catch (e:Dynamic) {}
            }
        }
        if (electronWebUtils == null)
            return;

        inline function hasFiles(ev:js.html.DragEvent):Bool {
            return ev.dataTransfer != null && ev.dataTransfer.types != null && ev.dataTransfer.types.indexOf('Files') != -1;
        }

        // Files are over the window, between their first `dragover` and a `dragleave` out of it or the drop
        var over = false;

        // How many files are dragged, when the browser tells it before the drop
        inline function countOf(ev:js.html.DragEvent):Int {
            var items = ev.dataTransfer.items;
            var count = 0;
            if (items != null) {
                for (i in 0...items.length) {
                    if (items[i].kind == 'file')
                        count++;
                }
            }
            return count > 0 ? count : -1;
        }

        // (without this the drop is refused, or the window loads the file)
        win.addEventListener('dragover', function(ev:js.html.DragEvent) {
            if (!hasFiles(ev))
                return;
            ev.preventDefault();
            app.throttle.markActive();
            if (!over) {
                over = true;
                app.events.filesDragEnter(x(ev), y(ev), countOf(ev), windowId);
            }
            else {
                app.events.filesDragMove(x(ev), y(ev), windowId);
            }
        });
        win.addEventListener('dragleave', function(ev:js.html.DragEvent) {
            // (a drag that goes from an element of the page to another has where it goes; one that leaves the window has none)
            if (!over || ev.relatedTarget != null)
                return;
            over = false;
            app.throttle.markActive();
            app.events.filesDragLeave(windowId);
        });
        win.addEventListener('drop', function(ev:js.html.DragEvent) {
            if (!hasFiles(ev))
                return;
            ev.preventDefault();
            over = false;
            var paths:Array<String> = [];
            var files = ev.dataTransfer.files;
            for (i in 0...files.length) {
                var path:String = electronWebUtils.getPathForFile(files.item(i));
                if (path != null && path != '')
                    paths.push(path);
            }
            app.throttle.markActive();
            if (paths.length > 0) {
                app.events.filesDroppedAt(paths.copy(), x(ev), y(ev), windowId);
                app.events.filesDropped(paths, windowId);
            }
            else {
                app.events.filesDragLeave(windowId);
            }
        });

    }

    /** `windowHost`, looked for once: the exports of the Ceramic runner when the page runs in it. */
    function resolveWindowHost():Dynamic {

        if (!windowHostResolved) {
            windowHostResolved = true;
            if (windowHost == null && js.Browser.navigator.userAgent.toLowerCase().indexOf(' electron/') != -1) {
                try {
                    var remote:Dynamic = js.Syntax.code("require('@electron/remote')");
                    var found:Dynamic = remote.require('./app.js');
                    if (found != null && found.forWindow != null) {
                        // The app may have several windows like this one, each with its
                        // own page: the functions of the host bound to this window
                        var bound:Dynamic = found.forWindow(remote.getCurrentWebContents().id);
                        if (bound != null)
                            found = bound;
                    }
                    if (found != null && found.prepareChildWindow != null) {
                        windowHost = found;
                        var prefix:Null<String> = found.childWindowPrefix;
                        if (prefix != null)
                            hostWindowPrefix = prefix;
                    }
                }
                catch (e:Dynamic) {}
            }
        }
        return windowHost;

    }

    /**
     * What the host asks to put in the names of the windows this page opens:
     * a name given to `window.open()` is known to the whole application in
     * Electron, and an app may have several pages like this one that open
     * windows (empty for the first one).
     */
    var hostWindowPrefix:String = '';

    /** The name the host knows a window by. */
    inline function hostWindowName(windowId:Int):String {

        return windowId == webWindowId ? 'main' : 'clay-window-' + hostWindowPrefix + windowId;

    }

    function childWindow(windowId:Int):WebChildWindow {

        for (i in 0...childWindows.length) {
            if (childWindows[i].id == windowId)
                return childWindows[i];
        }
        return null;

    }

    inline function eventWindowId():Int {

        return eventChild != null ? eventChild.id : webWindowId;

    }

    /**
     * True in a host that opens windows for the page (see above), in a browser
     * that shows a part of a canvas (`object-view-box`, Chromium).
     */
    override function supportsMultipleWindows():Bool {

        if (resolveWindowHost() == null)
            return false;
        return js.Syntax.code("typeof CSS !== 'undefined' && CSS.supports != null && CSS.supports('object-view-box', 'inset(0px)')");

    }

    override function mainWindowId():Int {

        return webWindowId;

    }

    override function createWindow(config:clay.Config.WindowConfig):Int {

        if (!supportsMultipleWindows() || window == null)
            return -1;

        var host = resolveWindowHost();
        var id = nextWindowId++;
        var name = hostWindowName(id);
        var width = config.width > 0 ? config.width : 1;
        var height = config.height > 0 ? config.height : 1;
        var hasPosition = config.x != 0 || config.y != 0;
        var parent:String = null;
        if (config.parentWindowId == webWindowId || childWindow(config.parentWindowId) != null)
            parent = hostWindowName(config.parentWindowId);

        // What the features of `window.open()` cannot say is given to the host first
        host.prepareChildWindow(name, {
            width: width,
            height: height,
            hasPosition: hasPosition,
            x: config.x,
            y: config.y,
            title: config.title,
            resizable: config.resizable,
            minWidth: config.minWidth,
            minHeight: config.minHeight,
            hidden: config.startsHidden,
            borderless: config.borderless,
            shadow: config.borderlessShadow,
            overlay: config.titleBarStyle == 1,
            buttonsX: config.titleBarButtonsX,
            buttonsY: config.titleBarButtonsY,
            alwaysOnTop: config.alwaysOnTop,
            focusable: config.focusable,
            transparent: config.transparent,
            utility: config.utility,
            parent: parent
        });

        // The window must keep its animation frames when it is behind others:
        // the loop runs from them while the main page is hidden
        var features = 'popup=yes,width=$width,height=$height,window-no-background-throttling=yes';
        if (hasPosition)
            features += ',left=${config.x},top=${config.y}';

        var opened:js.html.Window = null;
        try {
            opened = js.Browser.window.open('about:blank', name, features);
        }
        catch (e:Dynamic) {}
        if (opened == null || opened.document == null) {
            if (host.cancelChildWindow != null)
                host.cancelChildWindow(name);
            Log.warning('Web / Failed to open a window');
            return -1;
        }

        var child = new WebChildWindow();
        child.id = id;
        child.name = name;
        child.win = opened;
        child.document = opened.document;
        child.transparent = config.transparent;
        child.focusable = config.focusable;
        child.dpr = opened.devicePixelRatio == null ? 1.0 : opened.devicePixelRatio;
        // The clock of a window starts when it opens: the times it gives (animation
        // frames, events) are brought to the clock of the main page
        var origin:Null<Float> = untyped opened.performance.timeOrigin;
        var mainOrigin:Null<Float> = untyped js.Browser.window.performance.timeOrigin;
        child.timeOffset = origin != null && mainOrigin != null ? origin - mainOrigin : 0;

        var document = child.document;
        if (config.title != null)
            document.title = config.title;
        var background = config.transparent ? 'transparent' : '#000000';
        for (element in [document.documentElement, document.body]) {
            element.style.margin = '0';
            element.style.padding = '0';
            element.style.width = '100%';
            element.style.height = '100%';
            element.style.overflow = 'hidden';
            element.style.background = background;
        }

        // The canvas of the window: created with the document of that window
        var canvas:js.html.CanvasElement = cast document.createElement('canvas');
        canvas.id = app.config.runtime.windowId;
        canvas.style.display = 'block';
        canvas.style.position = 'fixed';
        canvas.style.left = '0';
        canvas.style.top = '0';
        canvas.style.width = '100%';
        canvas.style.height = '100%';
        canvas.style.background = background;
        canvas.style.outline = 'none';
        canvas.tabIndex = -1;
        document.body.appendChild(canvas);
        child.canvas = canvas;
        child.context = canvas.getContext('2d', { alpha: config.transparent });
        // What is copied replaces what the canvas held, its transparency included
        child.context.globalCompositeOperation = 'copy';

        // Until the window tells its size, the one it was asked with
        var cssWidth:Float = opened.innerWidth > 0 ? opened.innerWidth : width;
        var cssHeight:Float = opened.innerHeight > 0 ? opened.innerHeight : height;
        child.cssWidth = cssWidth;
        child.cssHeight = cssHeight;
        child.pixelWidth = Math.round(cssWidth * child.dpr);
        child.pixelHeight = Math.round(cssHeight * child.dpr);
        canvas.width = child.pixelWidth;
        canvas.height = child.pixelHeight;

        if (!canvasEnlarged) {
            mainPixelWidth = window.width;
            mainPixelHeight = window.height;
            canvasEnlarged = true;
        }
        childWindows.push(child);

        setupChildEvents(child);

        if (host.listenChildWindow != null)
            host.listenChildWindow(name, function(event:String, x:Int, y:Int) handleChildHostEvent(child, event, x, y));

        Log.debug('Web / Created window $id - ${child.pixelWidth}x${child.pixelHeight} pixels (${cssWidth}x${cssHeight}@${child.dpr}x)');

        // The canvas of the main window gets the pixels this window needs, now when
        // nothing is being drawn, else when the next frame starts
        canvasBackingDirty = true;
        if (!inRender)
            updateCanvasBacking();

        // It may be the one window that gets animation frames
        rescheduleFrame();

        return id;

    }

    override function destroyWindow(windowId:Int):Void {

        var child = childWindow(windowId);
        if (child == null)
            return;

        forgetChildWindow(child);

        var host = resolveWindowHost();
        if (host != null && host.closeChildWindow != null) {
            host.closeChildWindow(child.name);
        }
        else {
            try {
                child.win.close();
            }
            catch (e:Dynamic) {}
        }

    }

    /** A window is closed, or about to be: nothing is drawn in it or comes from it any more. */
    function forgetChildWindow(child:WebChildWindow):Void {

        if (child.closed)
            return;
        child.closed = true;
        childWindows.remove(child);
        if (currentChild == child)
            currentChild = null;
        if (eventChild == child)
            eventChild = null;

        // The canvas of the main window gets its size back when the next frame starts
        canvasBackingDirty = true;

        if (frameChild == child) {
            // The animation frame asked from that window never comes
            frameChild = null;
            if (framePending) {
                framePending = false;
                requestFrame();
            }
        }

    }

    function destroyChildWindows():Void {

        while (childWindows.length > 0)
            destroyWindow(childWindows[childWindows.length - 1].id);

    }

    override function windowExists(windowId:Int):Bool {

        return windowId == webWindowId || childWindow(windowId) != null;

    }

    override function windowIds():Array<Int> {

        var ids = [webWindowId];
        for (i in 0...childWindows.length)
            ids.push(childWindows[i].id);
        return ids;

    }

    /**
     * What is drawn from now on is for this window: in the area of the default
     * framebuffer that starts at `windowDrawOriginYOf(windowId)` (x 0, the size of
     * the window). The caller sets its viewport and its scissor to that area: a
     * clear without a scissor clears what was drawn for every window. What was
     * drawn for the window that was current is copied to it now. Nothing of the
     * state of the graphics context is changed.
     */
    override function makeWindowCurrent(windowId:Int):Void {

        var child:WebChildWindow = null;
        if (windowId != webWindowId) {
            child = childWindow(windowId);
            if (child == null)
                return;
        }
        if (child == currentChild)
            return;

        presentCurrentWindow();
        currentChild = child;

        // A window opened or made larger while drawing: its area is not there yet
        // (this clears the canvas, and the main window is asked to draw again)
        if (child != null && canvasBackingDirty)
            updateCanvasBacking();

    }

    override function currentWindowId():Int {

        return currentChild != null ? currentChild.id : webWindowId;

    }

    /**
     * The main window is drawn at the bottom of the canvas, the others in the area
     * above it, which the page never shows.
     */
    override function windowDrawOriginYOf(windowId:Int):Int {

        return windowId == webWindowId || childWindow(windowId) == null ? 0 : windowHeight();

    }

    /**
     * Copies what was drawn for the current window to its canvas. Nothing to do
     * for the main window: the page shows its part of the canvas.
     */
    function presentCurrentWindow():Void {

        var child = currentChild;
        if (child == null || child.closed)
            return;

        // Canvas coordinates start at the top: the area is above the main window
        var sourceY = window.height - windowHeight() - child.pixelHeight;
        if (sourceY < 0 || child.pixelWidth > window.width || child.pixelWidth <= 0 || child.pixelHeight <= 0)
            return;

        try {
            child.context.drawImage(
                window,
                0, sourceY, child.pixelWidth, child.pixelHeight,
                0, 0, child.pixelWidth, child.pixelHeight
            );
        }
        catch (e:Dynamic) {
            // The window went away without telling
            forgetChildWindow(child);
        }

    }

    /** `events.render()`, then what a frame owes the windows: the main one is current again. */
    function emitRender():Void {

        inRender = true;
        app.emitRender();
        inRender = false;

        if (currentChild != null) {
            presentCurrentWindow();
            currentChild = null;
        }

    }

    /**
     * Start of a frame with other windows open (or just closed): their sizes, and
     * the size the canvas of the main window needs for them.
     */
    function updateChildWindows():Void {

        var i = 0;
        while (i < childWindows.length) {
            var child = childWindows[i];
            var gone = false;
            try {
                gone = child.win.closed;
            }
            catch (e:Dynamic) {
                gone = true;
            }
            if (gone) {
                // Closed with no event (its process ended it)
                forgetChildWindow(child);
                app.emitWindowEvent(CLOSE, timestamp(), child.id, 0, 0);
                continue;
            }
            var dpr:Float = child.win.devicePixelRatio == null ? 1.0 : child.win.devicePixelRatio;
            if (child.boundsDirty || dpr != child.dpr)
                updateChildBounds(child);
            i++;
        }

        // Someone else may have given the canvas its usual size (the page does
        // when its own size changes)
        if (canvasBackingDirty || window.width != canvasBackingWidth() || window.height != canvasBackingHeight())
            updateCanvasBacking();

    }

    function updateChildBounds(child:WebChildWindow):Void {

        child.boundsDirty = !child.resizeObserved;

        var dpr:Float = child.win.devicePixelRatio == null ? 1.0 : child.win.devicePixelRatio;
        var cssWidth:Float = child.win.innerWidth;
        var cssHeight:Float = child.win.innerHeight;
        // A window that has no size yet (or is being closed) keeps the last one
        if (!(cssWidth > 0) || !(cssHeight > 0))
            return;

        var pixelWidth = ScreenMetrics.canvasPixelSize(child.devicePixelWidth, cssWidth, dpr);
        var pixelHeight = ScreenMetrics.canvasPixelSize(child.devicePixelHeight, cssHeight, dpr);

        child.cssWidth = cssWidth;
        child.cssHeight = cssHeight;

        if (dpr != child.dpr || pixelWidth != child.pixelWidth || pixelHeight != child.pixelHeight) {
            child.dpr = dpr;
            child.pixelWidth = pixelWidth;
            child.pixelHeight = pixelHeight;
            child.canvas.width = pixelWidth;
            child.canvas.height = pixelHeight;
            // The context is reset with the size of its canvas
            child.context.globalCompositeOperation = 'copy';
            canvasBackingDirty = true;
            app.emitWindowEvent(SIZE_CHANGED, timestamp(), child.id, pixelWidth, pixelHeight);
        }

    }

    /** Width the canvas of the main window needs: the one of the widest window. */
    function canvasBackingWidth():Int {

        var width = windowWidth();
        for (i in 0...childWindows.length) {
            if (childWindows[i].pixelWidth > width)
                width = childWindows[i].pixelWidth;
        }
        return width;

    }

    /** Height the canvas of the main window needs: the main window, and above it the tallest of the others. */
    function canvasBackingHeight():Int {

        var height = 0;
        for (i in 0...childWindows.length) {
            if (childWindows[i].pixelHeight > height)
                height = childWindows[i].pixelHeight;
        }
        return windowHeight() + height;

    }

    /**
     * Gives the canvas of the main window the pixels the windows need, and makes
     * it show only those of the main window. Its box in the page does not change:
     * `object-view-box` tells which part of its pixels fills it, the bottom left
     * `windowWidth()` by `windowHeight()`, one pixel of the canvas for one of the
     * screen as before. Changing the size of a canvas clears it: the main window
     * is asked to draw again (`EXPOSED`). With no other window left, the canvas
     * gets back the size and the style it has when there never was one.
     */
    function updateCanvasBacking():Void {

        canvasBackingDirty = false;

        if (!canvasEnlarged)
            return;

        var mainWidth = mainPixelWidth;
        var mainHeight = mainPixelHeight;
        var width = canvasBackingWidth();
        var height = canvasBackingHeight();
        var changed = false;

        if (window.width != width || window.height != height) {
            window.width = width;
            window.height = height;
            changed = true;
        }

        if (childWindows.length == 0) {
            // Now `windowWidth()` and `windowHeight()` are those of the canvas again
            canvasEnlarged = false;
            if (canvasViewBox != null) {
                canvasViewBox = null;
                window.style.removeProperty('object-view-box');
            }
        }
        else {
            var viewBox = 'inset(${height - mainHeight}px ${width - mainWidth}px 0px 0px)';
            if (viewBox != canvasViewBox) {
                canvasViewBox = viewBox;
                window.style.setProperty('object-view-box', viewBox);
            }
        }

        if (changed)
            app.emitWindowEvent(EXPOSED, timestamp(), webWindowId, 0, 0);

    }

/// Animation frames with more windows

    /**
     * Asks for the next animation frame: from the main page, or, while it is
     * hidden (minimized, covered: it gets none), from another window that is
     * shown, so that the windows still on screen keep being drawn. One request at
     * a time: there is never more than one loop.
     */
    function requestFrame():Void {

        framePending = true;
        var source = frameSourceChild();
        frameChild = source;
        if (source == null) {
            frameRequestId = js.Browser.window.requestAnimationFrame(loop);
        }
        else {
            frameRequestId = source.win.requestAnimationFrame(function(t:Float) {
                if (frameChild == source && !source.closed)
                    loop(t + source.timeOffset);
            });
        }

    }

    /** The window that gives the animation frames when the main page does not, or null for the main page. */
    function frameSourceChild():WebChildWindow {

        if (childWindows.length == 0 || !js.Browser.document.hidden)
            return null;
        for (i in 0...childWindows.length) {
            var child = childWindows[i];
            if (!child.closed && !child.document.hidden)
                return child;
        }
        return null;

    }

    /** A window was shown, hidden, opened or closed: the frame that is waited for is asked from the right one. */
    function rescheduleFrame():Void {

        if (!framePending)
            return;
        var source = frameSourceChild();
        if (source == frameChild)
            return;
        try {
            if (frameChild == null)
                js.Browser.window.cancelAnimationFrame(frameRequestId);
            else
                frameChild.win.cancelAnimationFrame(frameRequestId);
        }
        catch (e:Dynamic) {}
        requestFrame();

    }

/// Events of the other windows

    /** Runs a handler of the main window for an event that came to another one (see `eventChild`). */
    inline function withEventChild(child:WebChildWindow, handler:()->Void):Void {

        var previous = eventChild;
        eventChild = child;
        try {
            handler();
        }
        catch (e:Dynamic) {
            eventChild = previous;
            js.Lib.rethrow();
        }
        eventChild = previous;

    }

    function setupChildEvents(child:WebChildWindow):Void {

        var win = child.win;
        var document = child.document;
        var canvas = child.canvas;

        // Window events

        canvas.addEventListener('mouseenter', function(_) {
            if (!child.closed)
                app.emitWindowEvent(ENTER, timestamp(), child.id, 0, 0);
        });
        canvas.addEventListener('mouseleave', function(_) {
            if (!child.closed)
                app.emitWindowEvent(LEAVE, timestamp(), child.id, 0, 0);
        });

        // Size changes: the exact size in device pixels when the browser tells it.
        // The observer is the one of the window observed (its own layout)
        try {
            var observer:Dynamic = js.Syntax.code('new ({0}.ResizeObserver)({1})', win, (entries:Array<Dynamic>) -> {
                for (entry in entries) {
                    var sizes:Array<Dynamic> = entry.devicePixelContentBoxSize;
                    if (sizes != null && sizes.length > 0) {
                        child.devicePixelWidth = Math.round(sizes[0].inlineSize);
                        child.devicePixelHeight = Math.round(sizes[0].blockSize);
                    }
                }
                child.boundsDirty = true;
            });
            observer.observe(canvas, { box: 'device-pixel-content-box' });
            child.resizeObserved = true;
        }
        catch (e:Dynamic) {
            child.devicePixelWidth = -1;
            child.devicePixelHeight = -1;
        }
        win.addEventListener('resize', _ -> child.boundsDirty = true);

        document.addEventListener('visibilitychange', function(_) {
            if (child.closed)
                return;
            app.emitWindowEvent(document.hidden ? HIDDEN : SHOWN, timestamp(), child.id, 0, 0);
            refreshChildFocus(child);
            rescheduleFrame();
        });
        win.addEventListener('focus', _ -> refreshChildFocus(child));
        win.addEventListener('blur', _ -> refreshChildFocus(child));

        setupFileDrop(win, child.id, ev -> childMouseX(child, ev), ev -> childMouseY(child, ev));

        // The user closes the window: the app is told and decides (`destroyWindow()`),
        // as with a window of the system. The window stays until then.
        win.addEventListener('beforeunload', function(ev:js.html.Event) {
            if (child.closed)
                return;
            ev.preventDefault();
            untyped ev.returnValue = false;
            app.emitWindowEvent(CLOSE, timestamp(), child.id, 0, 0);
        });
        // The window goes away whatever the app says
        win.addEventListener('pagehide', function(_) {
            if (child.closed)
                return;
            forgetChildWindow(child);
            app.emitWindowEvent(CLOSE, timestamp(), child.id, 0, 0);
        });

        // Key events: those of the main window, with the id of this one

        document.addEventListener('keydown', function(ev:js.html.KeyboardEvent) {
            if (!child.closed)
                withEventChild(child, () -> handleKeyDown(ev));
        });
        document.addEventListener('keyup', function(ev:js.html.KeyboardEvent) {
            if (!child.closed)
                withEventChild(child, () -> handleKeyUp(ev));
        });
        document.addEventListener('keypress', function(ev:js.html.KeyboardEvent) {
            if (!child.closed)
                withEventChild(child, () -> handleKeyPress(ev));
        });

        // Text typed in an editable element of this window (it must be created
        // with `windowDocumentOf()`: an element of another document gets no
        // input method here)
        if (app.config.runtime.earlyTickOnInput) {
            var handleText = function(ev:js.html.Event) {
                if (!child.closed)
                    withEventChild(child, () -> handleTextEventForEarlyTick(ev));
            };
            document.addEventListener('input', handleText);
            document.addEventListener('compositionstart', handleText);
            document.addEventListener('compositionend', handleText);
        }

        // Mouse events

        canvas.addEventListener('contextmenu', handleContextMenu);

        win.addEventListener('mousedown', function(ev:js.html.MouseEvent) handleChildMouseButton(child, ev, true));
        win.addEventListener('mouseup', function(ev:js.html.MouseEvent) handleChildMouseButton(child, ev, false));
        win.addEventListener('mousemove', function(ev:js.html.MouseEvent) handleChildMouseMove(child, ev));
        canvas.addEventListener('wheel', function(ev:js.html.WheelEvent) handleChildWheel(child, ev), untyped { passive: false });

        // Keyboard focus: the canvas takes it when the window is clicked, unless
        // the user is typing into an element of the window
        win.addEventListener('pointerdown', _ -> grabChildKeyboardFocus(child));

    }

    function grabChildKeyboardFocus(child:WebChildWindow):Void {

        if (child.closed || !child.focusable)
            return;
        final active = child.document.activeElement;
        if (active != null && untyped (active.isContentEditable || active.matches('input, textarea, select')))
            return;
        child.canvas.focus();

    }

    function refreshChildFocus(child:WebChildWindow):Void {

        if (child.closed)
            return;
        final focused = !child.document.hidden && child.document.hasFocus();
        if (focused != child.focused) {
            child.focused = focused;
            app.emitWindowEvent(focused ? FOCUS_GAINED : FOCUS_LOST, timestamp(), child.id, 0, 0);
        }

    }

    /** What the page of a window cannot see by itself, told by the host. */
    function handleChildHostEvent(child:WebChildWindow, event:String, x:Int, y:Int):Void {

        if (child.closed)
            return;
        switch event {
            case 'move':
                app.emitWindowEvent(MOVED, timestamp(), child.id, x, y);
            case 'minimize':
                app.emitWindowEvent(MINIMIZED, timestamp(), child.id, 0, 0);
            case 'maximize':
                app.emitWindowEvent(MAXIMIZED, timestamp(), child.id, 0, 0);
            case 'restore' | 'unmaximize':
                app.emitWindowEvent(RESTORED, timestamp(), child.id, 0, 0);
            case 'enter-full-screen':
                app.emitWindowEvent(ENTER_FULLSCREEN, timestamp(), child.id, 0, 0);
            case 'leave-full-screen':
                app.emitWindowEvent(EXIT_FULLSCREEN, timestamp(), child.id, 0, 0);
            case _:
        }

    }

    // The canvas of a window fills it: the place of an event in the window is its place in the canvas

    inline function childMouseX(child:WebChildWindow, ev:js.html.MouseEvent):Int {
        return Math.floor(child.dpr * ev.clientX);
    }

    inline function childMouseY(child:WebChildWindow, ev:js.html.MouseEvent):Int {
        return Math.floor(child.dpr * ev.clientY);
    }

    /** `syncRightButton()` for another window. */
    function syncChildRightButton(child:WebChildWindow, ev:js.html.MouseEvent) {

        if (!child.rightButtonDown)
            return;

        final buttons:Null<Int> = ev.buttons;
        if (buttons != null && (buttons & 2) == 0) {
            child.rightButtonDown = false;
            app.input.emitMouseUp(childMouseX(child, ev), childMouseY(child, ev), 2, timestamp(), child.id);
        }

    }

    function handleChildMouseButton(child:WebChildWindow, ev:js.html.MouseEvent, down:Bool) {

        if (skipMouseEvents || child.closed)
            return;

        #if !clay_no_mouse_prevent_default
        ev.preventDefault();
        #end

        if (ev.button == 2)
            child.rightButtonDown = down;
        else
            syncChildRightButton(child, ev);

        if (down)
            app.input.emitMouseDown(childMouseX(child, ev), childMouseY(child, ev), ev.button, timestamp(), child.id);
        else
            app.input.emitMouseUp(childMouseX(child, ev), childMouseY(child, ev), ev.button, timestamp(), child.id);

        earlyTick();

    }

    function handleChildMouseMove(child:WebChildWindow, ev:js.html.MouseEvent) {

        if (skipMouseEvents || child.closed)
            return;

        noteEventForEarlyTick();

        #if !clay_no_mouse_prevent_default
        ev.preventDefault();
        #end

        syncChildRightButton(child, ev);

        var movementX = ev.movementX == null ? 0 : ev.movementX;
        var movementY = ev.movementY == null ? 0 : ev.movementY;
        movementX = Math.floor(movementX * child.dpr);
        movementY = Math.floor(movementY * child.dpr);

        app.input.emitMouseMove(childMouseX(child, ev), childMouseY(child, ev), movementX, movementY, timestamp(), child.id);

    }

    function handleChildWheel(child:WebChildWindow, ev:js.html.WheelEvent) {

        if (app.config.runtime.preventDefaultMouseWheel) {
            ev.preventDefault();
        }

        if (skipMouseEvents || child.closed)
            return;

        noteEventForEarlyTick();

        syncChildRightButton(child, ev);

        wheelWindowId = child.id;

        // As `handleWheel()`, with the time of the event on the clock of the main page
        if (ev.deltaMode == 0 && (app.config.runtime.wheelResampling || wheelResampler != null)) {
            if (wheelResampler == null)
                wheelResampler = new clay.WheelResampler();
            if (app.config.runtime.wheelResampling || wheelResampler.active) {
                final arrival = timestamp();
                var time = (ev.timeStamp + child.timeOffset) / 1000.0 - timestampStart;
                if (!(time <= arrival + 0.05 && time >= arrival - 1.0))
                    time = arrival;
                if (wheelResampler.add(time, arrival, ev.deltaX, ev.deltaY))
                    return;
            }
        }

        emitWheel(ev.deltaX, ev.deltaY, ev.deltaMode == 1 ? 1 : 0);

    }

/// The windows by their id

    /**
     * The document of a window. Elements shown in a window, and those that take
     * its text (an input method only works with an element of the document of
     * the window that has the keyboard), are created with it. Null for a window
     * that is not open.
     */
    public function windowDocumentOf(windowId:Int):js.html.HTMLDocument {

        if (windowId == webWindowId)
            return js.Browser.document;
        var child = childWindow(windowId);
        return child != null ? child.document : null;

    }

    /** The canvas a window shows: the WebGL canvas for the main one, a 2D canvas for another. */
    public function windowCanvasOf(windowId:Int):js.html.CanvasElement {

        if (windowId == webWindowId)
            return window;
        var child = childWindow(windowId);
        return child != null ? child.canvas : null;

    }

    /** x, y, width, height of the content of a window on the desktop, then visible, minimized, maximized, focused, fullscreen (1 or 0), from the host. */
    function hostWindowState(windowId:Int):Array<Int> {

        var host = resolveWindowHost();
        if (host == null || host.getChildWindowState == null || !windowExists(windowId))
            return null;
        return host.getChildWindowState(hostWindowName(windowId));

    }

    override function windowWidthOf(windowId:Int):Int {

        var child = windowId != webWindowId ? childWindow(windowId) : null;
        return child != null ? child.pixelWidth : windowWidth();

    }

    override function windowHeightOf(windowId:Int):Int {

        var child = windowId != webWindowId ? childWindow(windowId) : null;
        return child != null ? child.pixelHeight : windowHeight();

    }

    override function windowDevicePixelRatioOf(windowId:Int):Float {

        var child = windowId != webWindowId ? childWindow(windowId) : null;
        return child != null ? child.dpr : windowDevicePixelRatio();

    }

    override function windowPositionOf(windowId:Int, result:Array<Int>):Bool {

        var state = hostWindowState(windowId);
        if (state == null)
            return false;
        result[0] = state[0];
        result[1] = state[1];
        return true;

    }

    override function setWindowPositionOf(windowId:Int, x:Int, y:Int):Bool {

        var host = resolveWindowHost();
        if (host == null || host.setChildWindowPosition == null || !windowExists(windowId))
            return false;
        return host.setChildWindowPosition(hostWindowName(windowId), x, y) == true;

    }

    override function setWindowSizeOf(windowId:Int, width:Int, height:Int):Bool {

        var host = resolveWindowHost();
        if (host == null || host.setChildWindowSize == null || !windowExists(windowId))
            return false;
        return host.setChildWindowSize(hostWindowName(windowId), width, height) == true;

    }

    override function setWindowMinimumSizeOf(windowId:Int, width:Int, height:Int):Void {

        var host = resolveWindowHost();
        if (host != null && host.setChildWindowMinimumSize != null && windowExists(windowId))
            host.setChildWindowMinimumSize(hostWindowName(windowId), width, height);

    }

    override function setWindowTitleOf(windowId:Int, title:String):Void {

        if (windowId == webWindowId) {
            setWindowTitle(title);
            return;
        }
        var child = childWindow(windowId);
        if (child == null)
            return;
        // The window takes the title of its document
        child.document.title = title;
        var host = resolveWindowHost();
        if (host != null && host.setChildWindowTitle != null)
            host.setChildWindowTitle(child.name, title);

    }

    override function showWindowOf(windowId:Int):Void {

        var host = resolveWindowHost();
        if (host != null && host.showChildWindow != null && windowExists(windowId))
            host.showChildWindow(hostWindowName(windowId));

    }

    override function hideWindowOf(windowId:Int):Void {

        var host = resolveWindowHost();
        if (host != null && host.hideChildWindow != null && windowExists(windowId))
            host.hideChildWindow(hostWindowName(windowId));

    }

    override function isWindowVisibleOf(windowId:Int):Bool {

        var state = hostWindowState(windowId);
        if (state != null)
            return state[4] != 0 && state[5] == 0;
        if (windowId == webWindowId)
            return !js.Browser.document.hidden;
        return false;

    }

    override function minimizeWindowOf(windowId:Int):Void {

        var host = resolveWindowHost();
        if (host != null && host.minimizeChildWindow != null && windowExists(windowId))
            host.minimizeChildWindow(hostWindowName(windowId));

    }

    override function maximizeWindowOf(windowId:Int):Void {

        var host = resolveWindowHost();
        if (host != null && host.maximizeChildWindow != null && windowExists(windowId))
            host.maximizeChildWindow(hostWindowName(windowId));

    }

    override function restoreWindowOf(windowId:Int):Void {

        var host = resolveWindowHost();
        if (host != null && host.restoreChildWindow != null && windowExists(windowId))
            host.restoreChildWindow(hostWindowName(windowId));

    }

    override function isWindowMaximizedOf(windowId:Int):Bool {

        var state = hostWindowState(windowId);
        return state != null && state[6] != 0;

    }

    override function isWindowMinimizedOf(windowId:Int):Bool {

        var state = hostWindowState(windowId);
        return state != null && state[5] != 0;

    }

    override function isWindowFocusedOf(windowId:Int):Bool {

        if (windowId == webWindowId)
            return windowFocused;
        var child = childWindow(windowId);
        return child != null && child.focused;

    }

    override function activateWindowOf(windowId:Int):Void {

        var host = resolveWindowHost();
        if (host != null && host.focusChildWindow != null && windowExists(windowId))
            host.focusChildWindow(hostWindowName(windowId));

    }

    override function setWindowFullscreenOf(windowId:Int, fullscreen:Bool):Bool {

        var host = resolveWindowHost();
        if (host == null || host.setChildWindowFullscreen == null) {
            // In a browser the page asks for it itself
            return windowId == webWindowId ? setWindowFullscreen(fullscreen) : false;
        }
        if (!windowExists(windowId))
            return false;
        return host.setChildWindowFullscreen(hostWindowName(windowId), fullscreen) == true;

    }

    /** The frame of a window of the browser is chosen when it opens (`WindowConfig.borderless`): does nothing. */
    override function setWindowBorderlessOf(windowId:Int, borderless:Bool):Void {}

    /**
     * The title bar of a window of the browser is chosen when it opens
     * (`WindowConfig.titleBarStyle`): only the place of its buttons changes here.
     */
    override function setWindowTitleBarStyleOf(windowId:Int, style:Int, buttonsX:Float, buttonsY:Float):Void {

        var host = resolveWindowHost();
        if (host != null && host.setChildWindowButtonPosition != null && windowExists(windowId) && style == 1)
            host.setChildWindowButtonPosition(hostWindowName(windowId), buttonsX, buttonsY);

    }

    /**
     * The regions that move a window, as elements over its canvas that the host
     * reads (`-webkit-app-region: drag`, and `no-drag` for the regions that take
     * the clicks over a draggable one: later regions over earlier ones). No
     * element takes the mouse in the page. Resize regions are left to the system.
     * For the main window, see `setWindowHitRegions()`.
     */
    override function setWindowHitRegionsOf(windowId:Int, regions:Array<Float>):Void {

        if (windowId == webWindowId) {
            setWindowHitRegions(regions);
            return;
        }
        var child = childWindow(windowId);
        if (child == null)
            return;

        var document = child.document;
        if (child.hitRegionsElement == null) {
            if (regions.length == 0)
                return;
            var container = document.createElement('div');
            container.id = 'clay-hit-regions';
            container.style.position = 'fixed';
            container.style.left = '0';
            container.style.top = '0';
            container.style.width = '0';
            container.style.height = '0';
            container.style.pointerEvents = 'none';
            container.style.zIndex = '10';
            document.body.appendChild(container);
            child.hitRegionsElement = container;
        }

        final children = child.hitRegionsElement.children;
        var count = 0;
        var i = 0;
        while (i + 4 < regions.length) {
            final kind = Std.int(regions[i + 4]);
            final region = kind == 1 ? 'drag' : 'no-drag';
            var element:js.html.Element = count < children.length ? children[count] : null;
            if (element == null) {
                element = document.createElement('div');
                element.style.position = 'absolute';
                element.style.pointerEvents = 'none';
                child.hitRegionsElement.appendChild(element);
            }
            element.style.left = regions[i] + 'px';
            element.style.top = regions[i + 1] + 'px';
            element.style.width = regions[i + 2] + 'px';
            element.style.height = regions[i + 3] + 'px';
            element.style.setProperty('-webkit-app-region', region);
            count++;
            i += 5;
        }
        while (children.length > count) {
            child.hitRegionsElement.removeChild(children[children.length - 1]);
        }

    }

    /** A window of the browser has no menu of the system to show: does nothing. */
    override function showWindowMenuOf(windowId:Int, x:Float, y:Float):Void {}

    override function windowDisplayUsableBoundsOf(windowId:Int, result:Array<Int>):Bool {

        var host = resolveWindowHost();
        if (host == null || host.getChildWindowWorkArea == null || !windowExists(windowId))
            return false;
        var area:Array<Int> = host.getChildWindowWorkArea(hostWindowName(windowId));
        if (area == null)
            return false;
        for (i in 0...4)
            result[i] = area[i];
        return true;

    }

    override function setWindowIgnoresMouseOf(windowId:Int, ignores:Bool):Void {

        var host = resolveWindowHost();
        if (host == null || host.setChildWindowIgnoresMouse == null || windowId == webWindowId || !windowExists(windowId))
            return;
        host.setChildWindowIgnoresMouse(hostWindowName(windowId), ignores);

    }

    override function globalMousePosition(result:Array<Float>):Bool {

        var host = resolveWindowHost();
        if (host == null || host.getCursorScreenPoint == null)
            return false;
        var point:Array<Float> = host.getCursorScreenPoint();
        if (point == null)
            return false;
        result[0] = point[0];
        result[1] = point[1];
        return true;

    }

    /**
     * Nothing to ask for: while a button is down, the browser keeps giving the
     * mouse events to the window it went down in, outside of it too. True where
     * windows can be opened.
     */
    override function captureMouse(enabled:Bool):Bool {

        return resolveWindowHost() != null;

    }

    /**
     * The host does not know which window is in front of which: it answers
     * from the order in which they last got the keyboard, and never a tool
     * window that does not take it (`WindowConfig.utility` with `focusable`
     * false), as on native builds.
     */
    override function windowIdAtGlobalPoint(x:Float, y:Float):Int {

        var host = resolveWindowHost();
        if (host == null || host.childWindowAtPoint == null)
            return -1;
        var name:String = host.childWindowAtPoint(x, y);
        if (name == null)
            return -1;
        if (name == 'main')
            return webWindowId;
        for (i in 0...childWindows.length) {
            if (childWindows[i].name == name)
                return childWindows[i].id;
        }
        return -1;

    }

    override function displays(result:Array<Float>):Int {

        var host = resolveWindowHost();
        if (host == null || host.getDisplays == null)
            return 0;
        var values:Array<Float> = host.getDisplays();
        if (values == null)
            return 0;
        for (i in 0...values.length)
            result[i] = values[i];
        return Std.int(values.length / 5);

    }

/// Helpers

    inline public static function timestamp():Float {

        return (js.Browser.window.performance.now() / 1000.0) - timestampStart;

    }

    public static function defaultConfig():RuntimeConfig {

        return {
            windowId: 'app',
            windowParent: js.Browser.document.body,
            preventDefaultContextMenu: #if clay_allow_default_context_menu false #else true #end,
            preventDefaultMouseWheel: #if clay_allow_default_mouse_wheel false #else true #end,
            preventDefaultTouches: #if clay_allow_default_touches false #else true #end,
            wheelResampling: false,
            earlyTickOnInput: true,
            preventDefaultKeys: [
                KeyCode.LEFT, KeyCode.RIGHT, KeyCode.UP, KeyCode.DOWN,
                KeyCode.BACKSPACE, KeyCode.TAB, KeyCode.DELETE, KeyCode.SPACE
            ],
            mouseUseBrowserWindowEvents: true
        };

    }

}

/** A window opened with `WebRuntime.createWindow()`. */
private class WebChildWindow {

    public var id:Int = -1;

    /** The name the window was opened with, which the host knows it by */
    public var name:String = null;

    public var win:js.html.Window = null;

    public var document:js.html.HTMLDocument = null;

    /** The canvas that fills the window, and its 2D context: what was drawn for the window is copied to it */
    public var canvas:js.html.CanvasElement = null;

    public var context:js.html.CanvasRenderingContext2D = null;

    /** Size of the canvas, in pixels */
    public var pixelWidth:Int = 0;

    public var pixelHeight:Int = 0;

    public var cssWidth:Float = 0;

    public var cssHeight:Float = 0;

    public var dpr:Float = 1.0;

    /** Exact size of the canvas box in device pixels when the browser reports it, or -1 */
    public var devicePixelWidth:Int = -1;

    public var devicePixelHeight:Int = -1;

    /** Whether the size of the window may have changed since it was last read */
    public var boundsDirty:Bool = true;

    public var resizeObserved:Bool = false;

    /** What to add to a time given by this window (milliseconds) to get it on the clock of the main page */
    public var timeOffset:Float = 0;

    public var transparent:Bool = false;

    public var focusable:Bool = true;

    public var focused:Bool = false;

    /** Whether the window is closed, or was asked to close */
    public var closed:Bool = false;

    /** See `WebRuntime.rightButtonDown` */
    public var rightButtonDown:Bool = false;

    /** The elements of the regions that move the window (see `WebRuntime.setWindowHitRegionsOf()`) */
    public var hitRegionsElement:js.html.Element = null;

    public function new() {}

}

private class DOMKeys {

    /** This function takes the DOM keycode and translates it into the
        corresponding snow Keycodes value - but only if needed for special cases */
    public static function domKeyToKeyCode(keyCode:Int) {

        switch (keyCode) {

            case dom_shift:         return KeyCode.LSHIFT;     // TODO this is both left/right but returns left
            case dom_ctrl:          return KeyCode.LCTRL;      // TODO ^
            case dom_alt:           return KeyCode.LALT;       // TODO ^
            case dom_capslock:      return KeyCode.CAPSLOCK;

            case dom_pageup:        return KeyCode.PAGEUP;
            case dom_pagedown:      return KeyCode.PAGEDOWN;
            case dom_end:           return KeyCode.END;
            case dom_home:          return KeyCode.HOME;
            case dom_left:          return KeyCode.LEFT;
            case dom_up:            return KeyCode.UP;
            case dom_right:         return KeyCode.RIGHT;
            case dom_down:          return KeyCode.DOWN;
            case dom_printscr:      return KeyCode.PRINTSCREEN;
            case dom_insert:        return KeyCode.INSERT;
            case dom_delete:        return KeyCode.DELETE;

            case dom_lmeta:         return KeyCode.LMETA;
            case dom_rmeta:         return KeyCode.RMETA;
            case dom_meta:          return KeyCode.LMETA;

            case dom_kp_0:          return KeyCode.KP_0;
            case dom_kp_1:          return KeyCode.KP_1;
            case dom_kp_2:          return KeyCode.KP_2;
            case dom_kp_3:          return KeyCode.KP_3;
            case dom_kp_4:          return KeyCode.KP_4;
            case dom_kp_5:          return KeyCode.KP_5;
            case dom_kp_6:          return KeyCode.KP_6;
            case dom_kp_7:          return KeyCode.KP_7;
            case dom_kp_8:          return KeyCode.KP_8;
            case dom_kp_9:          return KeyCode.KP_9;
            case dom_kp_multiply:   return KeyCode.KP_MULTIPLY;
            case dom_kp_plus:       return KeyCode.KP_PLUS;
            case dom_kp_minus:      return KeyCode.KP_MINUS;
            case dom_kp_decimal:    return KeyCode.KP_DECIMAL;
            case dom_kp_divide:     return KeyCode.KP_DIVIDE;
            case dom_kp_numlock:    return KeyCode.NUMLOCKCLEAR;

            case dom_f1:            return KeyCode.F1;
            case dom_f2:            return KeyCode.F2;
            case dom_f3:            return KeyCode.F3;
            case dom_f4:            return KeyCode.F4;
            case dom_f5:            return KeyCode.F5;
            case dom_f6:            return KeyCode.F6;
            case dom_f7:            return KeyCode.F7;
            case dom_f8:            return KeyCode.F8;
            case dom_f9:            return KeyCode.F9;
            case dom_f10:           return KeyCode.F10;
            case dom_f11:           return KeyCode.F11;
            case dom_f12:           return KeyCode.F12;
            case dom_f13:           return KeyCode.F13;
            case dom_f14:           return KeyCode.F14;
            case dom_f15:           return KeyCode.F15;
            case dom_f16:           return KeyCode.F16;
            case dom_f17:           return KeyCode.F17;
            case dom_f18:           return KeyCode.F18;
            case dom_f19:           return KeyCode.F19;
            case dom_f20:           return KeyCode.F20;
            case dom_f21:           return KeyCode.F21;
            case dom_f22:           return KeyCode.F22;
            case dom_f23:           return KeyCode.F23;
            case dom_f24:           return KeyCode.F24;

            case dom_caret:         return KeyCode.CARET;
            case dom_exclaim:       return KeyCode.EXCLAIM;
            case dom_quotedbl:      return KeyCode.QUOTEDBL;
            case dom_hash:          return KeyCode.HASH;
            case dom_dollar:        return KeyCode.DOLLAR;
            case dom_percent:       return KeyCode.PERCENT;
            case dom_ampersand:     return KeyCode.AMPERSAND;
            case dom_underscore:    return KeyCode.UNDERSCORE;
            case dom_leftparen:     return KeyCode.LEFTPAREN;
            case dom_rightparen:    return KeyCode.RIGHTPAREN;
            case dom_asterisk:      return KeyCode.ASTERISK;
            case dom_plus:          return KeyCode.PLUS;
            case dom_pipe:          return KeyCode.BACKSLASH; // pipe
            case dom_minus:         return KeyCode.MINUS;
            // Chromium and Safari give these punctuation keys other codes than Firefox
            case dom_minus_chromium:     return KeyCode.MINUS;
            case dom_equals_chromium:    return KeyCode.EQUALS;
            case dom_semicolon_chromium: return KeyCode.SEMICOLON;
            case dom_leftbrace:     return KeyCode.LEFTBRACKET; // {, same code as [ on native...
            case dom_rightbrace:    return KeyCode.RIGHTBRACKET; // }, same code as ] on native...
            case dom_tilde:         return KeyCode.BACKQUOTE; // tilde

            case dom_audiomute:     return KeyCode.AUDIOMUTE;
            case dom_volumedown:    return KeyCode.VOLUMEDOWN;
            case dom_volumeup:      return KeyCode.VOLUMEUP;

            case dom_comma:         return KeyCode.COMMA;
            case dom_period:        return KeyCode.PERIOD;
            case dom_slash:         return KeyCode.SLASH;
            case dom_backquote:     return KeyCode.BACKQUOTE;
            case dom_leftbracket:   return KeyCode.LEFTBRACKET;
            case dom_rightbracket:  return KeyCode.RIGHTBRACKET;
            case dom_backslash:     return KeyCode.BACKSLASH;
            case dom_quote:         return KeyCode.QUOTE;

        }

        return keyCode;

    }

    // the keycodes below are dom specific keycodes mapped to snow input names
    // these values *come from the browser* dom spec codes only, some info here
    // http://www.w3.org/TR/DOM-Level-3-Events/#determine-keydown-keyup-keyCode

    static inline var dom_shift          = 16;
    static inline var dom_ctrl           = 17;
    static inline var dom_alt            = 18;
    static inline var dom_capslock       = 20;

    static inline var dom_pageup         = 33;
    static inline var dom_pagedown       = 34;
    static inline var dom_end            = 35;
    static inline var dom_home           = 36;
    static inline var dom_left           = 37;
    static inline var dom_up             = 38;
    static inline var dom_right          = 39;
    static inline var dom_down           = 40;
    static inline var dom_printscr       = 44;
    static inline var dom_insert         = 45;
    static inline var dom_delete         = 46;

    static inline var dom_lmeta          = 91;
    static inline var dom_rmeta          = 93;

    static inline var dom_kp_0           = 96;
    static inline var dom_kp_1           = 97;
    static inline var dom_kp_2           = 98;
    static inline var dom_kp_3           = 99;
    static inline var dom_kp_4           = 100;
    static inline var dom_kp_5           = 101;
    static inline var dom_kp_6           = 102;
    static inline var dom_kp_7           = 103;
    static inline var dom_kp_8           = 104;
    static inline var dom_kp_9           = 105;
    static inline var dom_kp_multiply    = 106;
    static inline var dom_kp_plus        = 107;
    static inline var dom_kp_minus       = 109;
    static inline var dom_kp_decimal     = 110;
    static inline var dom_kp_divide      = 111;
    static inline var dom_kp_numlock     = 144;

    static inline var dom_f1             = 112;
    static inline var dom_f2             = 113;
    static inline var dom_f3             = 114;
    static inline var dom_f4             = 115;
    static inline var dom_f5             = 116;
    static inline var dom_f6             = 117;
    static inline var dom_f7             = 118;
    static inline var dom_f8             = 119;
    static inline var dom_f9             = 120;
    static inline var dom_f10            = 121;
    static inline var dom_f11            = 122;
    static inline var dom_f12            = 123;
    static inline var dom_f13            = 124;
    static inline var dom_f14            = 125;
    static inline var dom_f15            = 126;
    static inline var dom_f16            = 127;
    static inline var dom_f17            = 128;
    static inline var dom_f18            = 129;
    static inline var dom_f19            = 130;
    static inline var dom_f20            = 131;
    static inline var dom_f21            = 132;
    static inline var dom_f22            = 133;
    static inline var dom_f23            = 134;
    static inline var dom_f24            = 135;

    static inline var dom_caret          = 160;
    static inline var dom_exclaim        = 161;
    static inline var dom_quotedbl       = 162;
    static inline var dom_hash           = 163;
    static inline var dom_dollar         = 164;
    static inline var dom_percent        = 165;
    static inline var dom_ampersand      = 166;
    static inline var dom_underscore     = 167;
    static inline var dom_leftparen      = 168;
    static inline var dom_rightparen     = 169;
    static inline var dom_asterisk       = 170;
    static inline var dom_plus           = 171;
    static inline var dom_pipe           = 172; //backslash
    static inline var dom_minus          = 173;
    static inline var dom_leftbrace      = 174;
    static inline var dom_rightbrace     = 175;
    static inline var dom_tilde          = 176;

    static inline var dom_audiomute      = 181;
    static inline var dom_volumedown     = 182;
    static inline var dom_volumeup       = 183;

    static inline var dom_semicolon_chromium = 186;
    static inline var dom_equals_chromium    = 187;
    static inline var dom_minus_chromium     = 189;

    static inline var dom_comma          = 188;
    static inline var dom_period         = 190;
    static inline var dom_slash          = 191;
    static inline var dom_backquote      = 192;
    static inline var dom_leftbracket    = 219;
    static inline var dom_rightbracket   = 221;
    static inline var dom_backslash      = 220;
    static inline var dom_quote          = 222;
    static inline var dom_meta           = 224;

}

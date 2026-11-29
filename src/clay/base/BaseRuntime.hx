package clay.base;

class BaseRuntime {

    /**
     * Clay app
     */
    public var app(default, null):Clay;

    public var name(default, null):String = null;

    function new(app:Clay) {

        this.app = app;

    }

    public function init():Void {}

    public function shutdown(immediate:Bool = false):Void {}

    public function ready():Void {}

    public function run():Bool {

        return true;

    }

    public function windowDevicePixelRatio():Float {

        return 1.0;

    }

    public function windowWidth():Int {

        return 0;

    }

    public function windowHeight():Int {

        return 0;

    }

/// More windows than the main one
//
// The main window is the one the app starts with: everything above, and
// every function of a runtime that names no window, is about it, as it was
// before a runtime could have more windows. The functions below take the id
// of a window: the id the events of that window carry (`windowId`). They
// work for the main window too.
//
// All the windows are drawn by the one graphics context of the app:
// textures, shaders, buffers and render targets are the same for all of
// them. `makeWindowCurrent` says which window what is drawn to the default
// framebuffer goes to.

    /**
     * Whether this runtime can open more windows than the main one. False
     * on mobile, and wherever the system gives an app a single surface:
     * `createWindow` then answers -1.
     */
    public function supportsMultipleWindows():Bool {

        return false;

    }

    /** The id of the main window, the one its events carry as `windowId`. */
    public function mainWindowId():Int {

        return 0;

    }

    /**
     * Opens a window and answers its id, or -1 when it could not be opened.
     * Of `config`: `x`, `y` (both 0: where the system puts it), `width`,
     * `height`, `title`, `resizable`, `borderless`, `borderlessShadow`,
     * `minWidth`, `minHeight`, `startsHidden`, `titleBarStyle`,
     * `titleBarButtonsX`, `titleBarButtonsY`, `utility`, `alwaysOnTop`,
     * `focusable`, `transparent`, `parentWindowId`.
     */
    public function createWindow(config:clay.Config.WindowConfig):Int {

        return -1;

    }

    /**
     * Closes a window opened with `createWindow`. The main window is not
     * closed this way: it lasts as long as the app (hide it instead).
     */
    public function destroyWindow(windowId:Int):Void {}

    /** Whether `windowId` is the main window or a window that is open. */
    public function windowExists(windowId:Int):Bool {

        return windowId == mainWindowId();

    }

    /** The ids of the windows that are open, the main one first. */
    public function windowIds():Array<Int> {

        return [mainWindowId()];

    }

    /**
     * What is drawn to the default framebuffer from now on goes to this
     * window, until another one is made current. A window that was made
     * current during a frame is presented at the end of that frame. The
     * main window is the current one when a frame starts.
     */
    public function makeWindowCurrent(windowId:Int):Void {}

    /**
     * Where the caller must draw what is for the window that is current,
     * in the default framebuffer: the y of the bottom of its area, in
     * pixels from the bottom of the framebuffer (its x is always 0, its
     * size is `windowWidthOf` by `windowHeightOf`). 0 where each window has
     * a framebuffer of its own. A runtime that draws every window with one
     * surface (the web) gives the other windows an area above the one of
     * the main window, which is never shown: the main window can then be
     * drawn at any time of the frame, before or after them.
     */
    public function windowDrawOriginYOf(windowId:Int):Int {

        return 0;

    }

    /** The window that is current (see `makeWindowCurrent`). */
    public function currentWindowId():Int {

        return mainWindowId();

    }

    /** Width of the drawable of a window, in pixels. */
    public function windowWidthOf(windowId:Int):Int {

        return windowWidth();

    }

    /** Height of the drawable of a window, in pixels. */
    public function windowHeightOf(windowId:Int):Int {

        return windowHeight();

    }

    /** How many pixels of its drawable a window has for one of its logical units. */
    public function windowDevicePixelRatioOf(windowId:Int):Float {

        return windowDevicePixelRatio();

    }

    /** Position of a window on the desktop, in the units of the desktop: `result[0]` and `result[1]`. False when unknown. */
    public function windowPositionOf(windowId:Int, result:Array<Int>):Bool {

        return false;

    }

    public function setWindowPositionOf(windowId:Int, x:Int, y:Int):Bool {

        return false;

    }

    /** Sets the size of a window, in logical units. */
    public function setWindowSizeOf(windowId:Int, width:Int, height:Int):Bool {

        return false;

    }

    public function setWindowMinimumSizeOf(windowId:Int, width:Int, height:Int):Void {}

    public function setWindowTitleOf(windowId:Int, title:String):Void {}

    public function showWindowOf(windowId:Int):Void {}

    public function hideWindowOf(windowId:Int):Void {}

    /** Whether a window is shown: not hidden, and not minimized. */
    public function isWindowVisibleOf(windowId:Int):Bool {

        return true;

    }

    public function minimizeWindowOf(windowId:Int):Void {}

    public function maximizeWindowOf(windowId:Int):Void {}

    public function restoreWindowOf(windowId:Int):Void {}

    public function isWindowMaximizedOf(windowId:Int):Bool {

        return false;

    }

    public function isWindowMinimizedOf(windowId:Int):Bool {

        return false;

    }

    public function isWindowFocusedOf(windowId:Int):Bool {

        return windowId == mainWindowId();

    }

    /** Brings a window to the front and gives it the keyboard. */
    public function activateWindowOf(windowId:Int):Void {}

    public function setWindowFullscreenOf(windowId:Int, fullscreen:Bool):Bool {

        return false;

    }

    public function setWindowBorderlessOf(windowId:Int, borderless:Bool):Void {}

    /** The title bar of a window on macOS (see `WindowConfig.titleBarStyle`). */
    public function setWindowTitleBarStyleOf(windowId:Int, style:Int, buttonsX:Float, buttonsY:Float):Void {}

    /**
     * The regions of a window the system handles itself (moving the window,
     * its buttons): flat `x, y, width, height, kind` in logical units, as
     * for the main window.
     */
    public function setWindowHitRegionsOf(windowId:Int, regions:Array<Float>):Void {}

    /** Shows the menu of the system for a window, at a point of that window. */
    public function showWindowMenuOf(windowId:Int, x:Float, y:Float):Void {}

    /** The bounds of the desktop a window can use on its display: `x, y, width, height` in `result`. */
    public function windowDisplayUsableBoundsOf(windowId:Int, result:Array<Int>):Bool {

        return false;

    }

    /**
     * Whether the mouse goes through a window to what is under it (the
     * window that shows a drag under the pointer). Does nothing where the
     * system cannot, and for the main window.
     */
    public function setWindowIgnoresMouseOf(windowId:Int, ignores:Bool):Void {}

    /**
     * Number of desktop units (the unit of `windowPositionOf`) per logical
     * unit of the size of a window: 1 where the system counts in points,
     * the scale of the display the window is on where it counts in pixels.
     */
    public function windowDesktopScaleOf(windowId:Int):Float {

        return 1.0;

    }

    /**
     * Where the pointer is on the desktop, in the units of the desktop:
     * `result[0]` and `result[1]`. False when the system does not tell
     * (Wayland).
     */
    public function globalMousePosition(result:Array<Float>):Bool {

        return false;

    }

    /**
     * Keeps the mouse events coming to the window that has the pointer down
     * while the pointer is outside of every window of the app (a drag that
     * leaves its window). False when the system cannot.
     */
    public function captureMouse(enabled:Bool):Bool {

        return false;

    }

    /**
     * The window of the app that is under a point of the desktop, the one
     * in front when several are, or -1 when none is (or when the system
     * does not tell where the windows are).
     */
    public function windowIdAtGlobalPoint(x:Float, y:Float):Int {

        return -1;

    }

    /**
     * The displays of the desktop: for each, `x, y, width, height` of the
     * bounds an app can use, then its scale, flat in `result`. Answers how
     * many displays there are.
     */
    public function displays(result:Array<Float>):Int {

        return 0;

    }

}

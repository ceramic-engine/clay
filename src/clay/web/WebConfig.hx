package clay.web;

@:structInit
@:publicFields
class WebConfig {

    var windowId:String = 'app';

    var windowParent:js.html.Element = js.Browser.document.body;

    var preventDefaultContextMenu:Bool = #if clay_allow_default_context_menu false #else true #end;

    var preventDefaultMouseWheel:Bool = #if clay_allow_default_mouse_wheel false #else true #end;

    var preventDefaultTouches:Bool = #if clay_allow_default_touches false #else true #end;

    /**
     * Deliver smooth scrolling (wheel events in pixels: trackpads, smooth wheels) on the beat
     * of the frames when the browser dispatches it unevenly (Safari): see `clay.WheelResampler`.
     * Line and page deltas always go through untouched.
     */
    var wheelResampling:Bool = false;

    /**
     * Early tick on input (default `true`). While the app renders on demand and no continuous
     * rendering is going on (see `Clay.renderContinuous`), a discrete input event (key, text,
     * mouse button, touch down or up) is ticked and rendered at once from its DOM event
     * handler, at most once per refresh period, instead of at the next animation frame. An
     * app that draws every frame never ticks early. When `false`, every tick comes from an
     * animation frame. Read once at startup for the text listeners, then at each event.
     */
    var earlyTickOnInput:Bool = true;

    /**
     * Even frame times (default `true`). The times a browser gives for its animation frames can
     * be a few milliseconds off the pace of the display, which makes motion shake although no
     * frame is missed. The time that went by is then counted in refresh periods of the display:
     * see `clay.FrameClock`. When `false`, the times are used as the browser gives them. Read
     * at each frame.
     */
    var evenFrameTimes:Bool = true;

    /**
     * Draw again between two updates (default `true`). With a target update rate under the
     * refresh rate of the display (60 updates per second on a 120 Hz display), only one
     * animation frame out of two updates the app. A canvas drawn on one frame out of two is not
     * shown evenly by the browser: measured in Chrome on a 120 Hz display of a Mac, more than a
     * third of the images came a refresh early or late (8 ms, then 25 ms, instead of 17 ms
     * twice). When the same image is drawn again on the frames in between, each one stays on
     * screen for exactly two refreshes. When `false`, these frames draw nothing. Read at each
     * frame.
     */
    var redrawBetweenUpdates:Bool = true;

    var preventDefaultKeys:Array<KeyCode> = [
        KeyCode.LEFT, KeyCode.RIGHT, KeyCode.UP, KeyCode.DOWN,
        KeyCode.BACKSPACE, KeyCode.TAB, KeyCode.DELETE, KeyCode.SPACE
    ];

    var mouseUseBrowserWindowEvents:Bool = true;

}

package clay.sdl;

#if clay_present_probe

import haxe.ds.Vector;

/**
 * Records what each frame of the SDL runtime did around its waits and its presents, to find
 * out why frames are irregular (compiled with the define `clay_present_probe` only).
 *
 * The runtime writes the fields of the frame being made, then `commit()` copies them to a
 * ring of the last `CAPACITY` frames. Nothing is allocated and nothing is logged while frames
 * are recorded. Times are seconds on the clock of the runtime (`timestamp.Timestamp`),
 * durations are seconds. A field left at 0 was not reached by the frame.
 */
class PresentProbe {

    /** Frames kept. */
    public static inline final CAPACITY:Int = 16384;

    /** Other windows whose swaps are recorded one by one. */
    public static inline final MAX_EXTRA:Int = 4;

    /** Clears of the screen recorded one by one. */
    public static inline final MAX_CLEARS:Int = 6;

    /** Time the wait for the drawable at the start of the frame began. */
    public static inline final WAIT_START:Int = 0;

    /** Time that wait returned. */
    public static inline final WAIT_END:Int = 1;

    /** Time the frame pacing asked to sleep until (0: not paced). */
    public static inline final PACE_UNTIL:Int = 2;

    /** Duration of the sleep that was asked. */
    public static inline final SLEEP_ASKED:Int = 3;

    /** Duration the sleep really took. */
    public static inline final SLEEP_REAL:Int = 4;

    /** Time the work of the frame began (the events are read from there). */
    public static inline final WORK_START:Int = 5;

    /** Time the presents began (the update and the draw calls are done). */
    public static inline final PRESENT_START:Int = 6;

    /** Time the presents of the other windows were over, the main window current again. */
    public static inline final EXTRA_END:Int = 7;

    /** Time the swap of the main window began. */
    public static inline final MAIN_SWAP_START:Int = 8;

    /** Time the swap of the main window returned. */
    public static inline final MAIN_SWAP_END:Int = 9;

    /** Time the frame was over. */
    public static inline final FRAME_END:Int = 10;

    /** Work time given to the pacer. */
    public static inline final WORK:Int = 11;

    /** Time spent in clears of the screen during the work (taken out of the work time). */
    public static inline final CLEAR_TIME:Int = 12;

    /** 1 when the frame was presented. */
    public static inline final SWAPPED:Int = 13;

    /** 1 when the frame waited for its drawable first. */
    public static inline final WAITED_FIRST:Int = 14;

    /** Period the pacer believes. */
    public static inline final PERIOD:Int = 15;

    /** Consistent returns in a row seen by the pacer. */
    public static inline final LOCKED:Int = 16;

    /** Margin of the last paced frame. */
    public static inline final MARGIN:Int = 17;

    /** Worst recent work as the pacer uses it. */
    public static inline final WORST_WORK:Int = 18;

    /** Misses counted by the pacer so far. */
    public static inline final MISSES:Int = 19;

    /** Paced misses counted by the pacer so far. */
    public static inline final PACED_MISSES:Int = 20;

    /** Frames whose wait blocked, as counted by the pacer so far. */
    public static inline final BLOCKED_FRAMES:Int = 21;

    /** Frames paced so far. */
    public static inline final PACED_FRAMES:Int = 22;

    /** 1 while pacing is turned off by misses. */
    public static inline final PACER_OFF:Int = 23;

    /** 1 when the gate lets frames wait first. */
    public static inline final GATE_ACTIVE:Int = 24;

    /** 1 when the gate found the wait not to block. */
    public static inline final GATE_DISABLED:Int = 25;

    /** Drops of the gate so far. */
    public static inline final GATE_DROPS:Int = 26;

    /** 1 when the main window has the focus. */
    public static inline final FOCUSED:Int = 27;

    /** Bit 0: the main window is occluded. Bit 1 + i: the other window i is. */
    public static inline final OCCLUDED:Int = 28;

    /** Other windows presented by the frame. */
    public static inline final EXTRA_COUNT:Int = 29;

    /** Clears of the screen made during the work of the frame (the clear of the wait first is not one of them). */
    public static inline final CLEAR_COUNT:Int = 30;

    /** For each other window presented: time to make it current and set its swap interval. */
    public static inline final EXTRA_SETUP:Int = 31;

    /** For each other window presented: duration of its swap. */
    public static inline final EXTRA_SWAP:Int = EXTRA_SETUP + MAX_EXTRA;

    /** For each clear of the screen: its duration. */
    public static inline final CLEAR_DURATION:Int = EXTRA_SWAP + MAX_EXTRA;

    /** For each clear of the screen: the window it went to (0: main, 1 + i: other window i). */
    public static inline final CLEAR_WINDOW:Int = CLEAR_DURATION + MAX_CLEARS;

    /** Period of the display as the runtime gives it to the pacer. */
    public static inline final NOMINAL:Int = CLEAR_WINDOW + MAX_CLEARS;

    /** Time the events were all read. */
    public static inline final EVENTS_END:Int = NOMINAL + 1;

    /** Time the update was over (the draw calls follow). */
    public static inline final TICK_END:Int = NOMINAL + 2;

    /** 1 while the main window is not shown yet (created hidden) or was hidden since. */
    public static inline final WINDOW_HIDDEN:Int = NOMINAL + 3;

    /** Duration of the wait for the GPU before the swap of the main window (see `finishBeforeSwap`). */
    public static inline final FINISH:Int = NOMINAL + 4;

    public static inline final STRIDE:Int = NOMINAL + 5;

    /**
     * An experiment, off by default: the frame waits for the GPU to be done with its draw calls
     * before it is presented (`glFinish`), and how long that took is recorded. It tells whether
     * a frame that was presented late was held by the GPU. It changes what is measured: the
     * work of the frame then includes that wait.
     */
    public static var finishBeforeSwap:Bool = false;

    /** Frames committed so far. */
    public static var frames(default, null):Int = 0;

    /** The window the draw calls go to now (0: main, 1 + i: other window i). */
    public static var currentWindow:Int = 0;

    static var ring:Vector<Float> = zeros(CAPACITY * STRIDE);

    static var current:Vector<Float> = zeros(STRIDE);

    static function zeros(length:Int):Vector<Float> {
        final values = new Vector<Float>(length);
        for (i in 0...length) values[i] = 0;
        return values;
    }

    public static inline function set(field:Int, value:Float):Void {
        current[field] = value;
    }

    public static inline function flag(field:Int, value:Bool):Void {
        current[field] = value ? 1 : 0;
    }

    /** Another window was presented: what it took to set it up and to swap it. */
    public static function extraSwapped(setup:Float, swap:Float):Void {
        final index = Std.int(current[EXTRA_COUNT]);
        if (index < MAX_EXTRA) {
            current[EXTRA_SETUP + index] = setup;
            current[EXTRA_SWAP + index] = swap;
        }
        current[EXTRA_COUNT] = index + 1;
    }

    /** The screen of the current window was cleared. */
    public static function cleared(duration:Float):Void {
        final index = Std.int(current[CLEAR_COUNT]);
        if (index < MAX_CLEARS) {
            current[CLEAR_DURATION + index] = duration;
            current[CLEAR_WINDOW + index] = currentWindow;
        }
        current[CLEAR_COUNT] = index + 1;
    }

    /** The frame is over: keeps its fields and starts the next one. */
    public static function commit():Void {
        final base = (frames % CAPACITY) * STRIDE;
        for (i in 0...STRIDE) {
            ring[base + i] = current[i];
            current[i] = 0;
        }
        frames++;
    }

    /** A field of a frame (`frame` counts from the first frame committed). */
    public static inline function get(frame:Int, field:Int):Float {
        return ring[(frame % CAPACITY) * STRIDE + field];
    }

    /** Whether a frame is still in the ring. */
    public static inline function has(frame:Int):Bool {
        return frame >= 0 && frame < frames && frame >= frames - CAPACITY;
    }

    /** The names of the columns of `line()`. */
    public static function header():String {
        final names = ['frame', 'waitStart', 'waitEnd', 'paceUntil', 'sleepAsked', 'sleepReal', 'workStart', 'presentStart', 'extraEnd',
            'mainSwapStart', 'mainSwapEnd', 'frameEnd', 'work', 'clearTime', 'swapped', 'waitedFirst', 'period', 'locked', 'margin', 'worstWork',
            'misses', 'pacedMisses', 'blockedFrames', 'pacedFrames', 'pacerOff', 'gateActive', 'gateDisabled', 'gateDrops', 'focused', 'occluded',
            'extraCount', 'clearCount'];
        for (i in 0...MAX_EXTRA) names.push('extraSetup' + i);
        for (i in 0...MAX_EXTRA) names.push('extraSwap' + i);
        for (i in 0...MAX_CLEARS) names.push('clear' + i);
        for (i in 0...MAX_CLEARS) names.push('clearWindow' + i);
        names.push('nominal');
        names.push('eventsEnd');
        names.push('tickEnd');
        names.push('hidden');
        names.push('finish');
        return names.join(',');
    }

    /**
     * A frame as a line of values separated by commas, in milliseconds: the times count from
     * `origin` (0 stays 0: not reached).
     */
    public static function line(frame:Int, origin:Float):String {
        final buffer = new StringBuf();
        buffer.add(frame);
        for (field in 0...STRIDE) {
            buffer.add(',');
            final value = get(frame, field);
            if ((field <= FRAME_END && field != SLEEP_ASKED && field != SLEEP_REAL) || field == EVENTS_END || field == TICK_END) {
                buffer.add(value == 0 ? '0' : milli(value - origin));
            }
            else if (field == SLEEP_ASKED || field == SLEEP_REAL || field == WORK || field == CLEAR_TIME || field == PERIOD || field == NOMINAL || field == MARGIN
                || field == WORST_WORK || field == FINISH || (field >= EXTRA_SETUP && field < CLEAR_WINDOW)) {
                buffer.add(milli(value));
            }
            else {
                buffer.add(Std.int(value));
            }
        }
        return buffer.toString();
    }

    static function milli(seconds:Float):String {
        return Std.string(Math.round(seconds * 100000) / 100);
    }

}

#end

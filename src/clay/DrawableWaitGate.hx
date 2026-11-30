package clay;

/**
 * Decides whether a render loop waits for its drawable first (at the start of the frame,
 * before reading the input) or lets the wait happen where it always did (in the first draw
 * call of the frame, after the update).
 *
 * Waiting first shows input one vsync earlier, but it costs a whole period when the work of
 * a frame does not fit in what is left of the period: the frame is shown one vsync late, and
 * with every frame over budget the loop falls to half the display rate (measured: 29.9
 * instead of 49.7 frames per second with 20 ms frames at 60 Hz). So the loop stops waiting
 * first while frames come close to that limit, and resumes once they are calm again.
 *
 * This class is pure logic: no platform call, no clock. Times are given by the caller, in
 * seconds.
 *
 * One reference, the deadline of `FramePacer`: a frame that starts at the drawable return
 * must end before `period - floor`. The decision looks at the recent frames as a whole, not
 * at the last ones only: what matters is how often a frame comes close to the deadline.
 * Measured at 60 Hz with a deadline of 12.67 ms, a frame that waited first missed its vsync
 * 2 times out of 100 with 10 to 11 ms of work, 12 with 11 to 12 ms, 39 with 12 to 13 ms and
 * 83 with 13 to 14 ms. Without waiting first none of them misses (the update runs while the
 * drawable is not there yet), so an app whose frames take 8 to 14 ms is better off there.
 * - A frame is near the deadline when its work exceeds `nearShare` of it, calm when it is
 *   within `calmShare` of it.
 * - Drop: `slowFrames` frames near the deadline among the last `window` frames, in a row or
 *   not. One or two long frames now and then (a GC pause) change nothing.
 * - Resume: `fastFrames` calm frames in a row. A frame that is not calm restarts the count.
 * - Backoff against flapping (`RetryBackoff`): when a drop comes less than a second after a
 *   resume, the run needed to resume doubles, up to `backoffCap` seconds of frames. It halves
 *   again after each 5 seconds of waiting first without a drop: the time spent without
 *   waiting first is not a calm time. A loading screen followed by fast frames resumes
 *   after `fastFrames` frames, an app at the limit of its budget settles in the fallback.
 *
 * It also checks the assumption the whole scheme rests on, that the wait at the start of the
 * frame is the one that blocks: when it returned at once on nearly every frame that should
 * have blocked (`CHECK_FRAMES` such frames, fewer than `CHECK_MIN_BLOCKED` of them blocked),
 * `disabled` is set for the rest of the session.
 */
class DrawableWaitGate {

    /** Frames looked at by the check of the blocking wait. */
    public static inline var CHECK_FRAMES:Int = 120;

    /** Blocked waits below which, out of `CHECK_FRAMES`, the wait is declared not blocking. */
    public static inline var CHECK_MIN_BLOCKED:Int = 12;

    /** Frames near the deadline, among the last `window` frames, that stop waiting first. */
    public var slowFrames:Int = 3;

    /** Calm frames in a row that resume waiting first (before backoff). */
    public var fastFrames:Int = 60;

    /** Frames looked at by the drop rule (frames, not time). */
    public var window(default, set):Int = 120;

    /** A frame is near the deadline when its work exceeds this share of it. */
    public var nearShare:Float = 0.9;

    /** A frame is calm when its work is within this share of the deadline. */
    public var calmShare:Float = 0.8;

    /** Longest run needed to resume once doubled by the backoff, in seconds of frames. */
    public var backoffCap:Float = 2.0;

    /** False while waiting first is dropped because frames come close to the deadline. */
    public var waitFirst(default, null):Bool = true;

    /** True once the wait at the start of the frame was found not to block: off for the session. */
    public var disabled(default, null):Bool = false;

    /** Times the run needed to resume was doubled and not halved back yet (0: no backoff). */
    public var backoff(get, never):Int;
    inline function get_backoff():Int {
        return retry.level;
    }

    var retry:RetryBackoff = new RetryBackoff();

    /** Drops so far. */
    public var drops(default, null):Int = 0;

    /** Resumes so far. */
    public var resumes(default, null):Int = 0;

    /** For each of the last `window` frames since waiting first resumed: it was near the deadline. */
    var nears:Array<Bool> = [];

    var nearIndex:Int = 0;

    /** Entries of `nears` that are true. */
    var nearCount:Int = 0;

    var fastRun:Int = 0;

    var lastSlow:Bool = false;

    var checked:Int = 0;

    var checkedBlocked:Int = 0;

    public function new() {}

    function set_window(value:Int):Int {
        if (value < 1) value = 1;
        if (value != window) {
            window = value;
            forgetNears();
        }
        return value;
    }

    function forgetNears():Void {
        nears.resize(0);
        nearIndex = 0;
        nearCount = 0;
    }

    /** Whether the next frame should wait for its drawable first. */
    public var active(get, never):Bool;
    inline function get_active():Bool {
        return waitFirst && !disabled;
    }

    /** Calm frames in a row needed to resume, backoff included. */
    public function requiredRun(period:Float):Int {

        var run = fastFrames;
        if (backoff > 0) {
            var cap = capRun(period);
            for (i in 0...backoff) {
                run *= 2;
                if (run >= cap) {
                    run = cap;
                    break;
                }
            }
        }
        return run;

    }

    function capRun(period:Float):Int {

        var cap = period > 0 ? Math.ceil(backoffCap / period) : fastFrames;
        return cap < fastFrames ? fastFrames : cap;

    }

    /**
     * A frame was presented at `now`. `work` is the time from reading the input to the end
     * of the present, without the wait for the drawable; `deadline` is `period - floor`.
     */
    public function frameDone(work:Float, deadline:Float, period:Float, now:Float):Void {

        // (the waits after a frame over the deadline are left out of the blocking check)
        lastSlow = work > deadline;

        if (waitFirst) {
            retry.update(now);
            var near = work > nearShare * deadline;
            if (nears.length < window) {
                nears.push(near);
            }
            else {
                if (nears[nearIndex]) nearCount--;
                nears[nearIndex] = near;
                nearIndex = (nearIndex + 1) % window;
            }
            if (near) {
                nearCount++;
                if (nearCount >= slowFrames) {
                    waitFirst = false;
                    drops++;
                    fastRun = 0;
                    forgetNears();
                    // A doubling counts only while it still changes the run needed
                    retry.failed(now, requiredRun(period) < capRun(period));
                }
            }
        }
        else {
            // Not a calm time: the backoff does not go down while frames do not wait first
            retry.hold(now);
            if (work > calmShare * deadline) {
                fastRun = 0;
            }
            else {
                fastRun++;
                if (fastRun >= requiredRun(period)) {
                    waitFirst = true;
                    resumes++;
                    fastRun = 0;
                    retry.retried(now);
                }
            }
        }

    }

    /**
     * The wait at the start of a frame returned, having blocked or not. `expected` tells
     * whether it should have blocked: the frame before was presented, vsync is on and the
     * window is in front. Waits after a slow frame are left out here (the drawable is free
     * by then).
     */
    public function waitDone(blocked:Bool, expected:Bool):Void {

        if (disabled || !expected || lastSlow) return;
        checked++;
        if (blocked) checkedBlocked++;
        if (checked >= CHECK_FRAMES) {
            if (checkedBlocked < CHECK_MIN_BLOCKED) disabled = true;
            checked = 0;
            checkedBlocked = 0;
        }

    }

}

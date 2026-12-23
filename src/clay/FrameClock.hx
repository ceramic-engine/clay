package clay;

/**
 * Gives an even time to the frames of a display.
 *
 * A display shows its frames at a regular pace, but the times a browser gives for them can be
 * uneven: in Chrome, in a window on a 60 Hz display, they were 14.6 to 18.8 ms apart. An app
 * that moves things by these times makes a short step, then a long one, each shown for just as
 * long: the motion shakes, although no frame is missed.
 *
 * So the time that went by is counted in whole refresh periods (one, or more when frames were
 * missed), with a slight correction at each frame that keeps it on the real time. The period is
 * measured over many frames, where the errors cancel out.
 *
 * The times are given back as they came as long as they are not those of a regular display: at
 * the start, after a pause, on a display with a variable refresh rate, or when they no longer
 * match the period.
 */
class FrameClock {

    /** Number of regular intervals needed before the times are evened. */
    static inline final SETTLE_COUNT:Int = 15;

    /** Number of intervals the period is measured on. */
    static inline final INTERVAL_COUNT:Int = 60;

    /**
     * How far a time can be from the one that is expected, as a part of the period. Beyond, it
     * is a real change and not an error on the time.
     */
    static inline final TOLERANCE:Float = 0.35;

    /** Part of the error corrected at each frame. */
    static inline final CORRECTION:Float = 0.05;

    /** Beyond this (seconds), it is a pause: the display itself may have changed. */
    static inline final LONGEST_INTERVAL:Float = 0.25;

    /** The even time never goes back, nor stands still. */
    static inline final MIN_STEP:Float = 0.001;

    /** Refresh period of the display (seconds), or 0 when the times are not evened. */
    public var period(default, null):Float = 0;

    /** The last times, in a ring, and the number of periods before each of them. */
    final times:Array<Float> = [for (_ in 0...INTERVAL_COUNT) 0.0];

    final beats:Array<Int> = [for (_ in 0...INTERVAL_COUNT) 0];

    var index:Int = 0;

    var count:Int = 0;

    /** Periods between the oldest time of the ring and the last one. */
    var totalBeats:Int = 0;

    var lastTime:Float = -1;

    var evenTime:Float = -1;

    final sorted:Array<Float> = [for (_ in 0...SETTLE_COUNT) 0.0];

    public function new() {}

    /**
     * To call at each frame of the display.
     * @param time Time of the frame, in seconds, as the browser gives it
     * @return The time to use for this frame
     */
    public function next(time:Float):Float {

        var interval = time - lastTime;
        if (lastTime < 0 || interval <= 0 || interval > LONGEST_INTERVAL) {
            restart(time);
            return evenTime;
        }
        lastTime = time;

        if (period > 0) {
            var passed = Math.round((time - evenTime) / period);
            if (passed < 1)
                passed = 1;
            var expected = evenTime + passed * period;
            var error = time - expected;
            if (Math.abs(error) <= period * TOLERANCE) {
                record(time, passed);
                measure();
                evenTime = expected + error * CORRECTION;
                return evenTime;
            }
            restart(time);
            return evenTime;
        }

        record(time, 1);
        if (count > SETTLE_COUNT)
            settle();
        advanceTo(time);
        return evenTime;

    }

    /** Measures the period again, from this time. */
    function restart(time:Float):Void {

        period = 0;
        count = 0;
        index = 0;
        totalBeats = 0;
        lastTime = time;
        record(time, 0);
        advanceTo(time);

    }

    inline function advanceTo(time:Float):Void {

        var least = evenTime + MIN_STEP;
        // Only just behind: a time far in the past is the one of another clock
        evenTime = evenTime >= 0 && time < least && least - time < LONGEST_INTERVAL ? least : time;

    }

    function record(time:Float, passed:Int):Void {

        // The oldest time leaves the ring: the periods that follow it are no longer counted
        if (count == INTERVAL_COUNT)
            totalBeats -= beats[(index + 1) % INTERVAL_COUNT];
        else
            count++;
        times[index] = time;
        beats[index] = passed;
        if (count > 1)
            totalBeats += passed;
        index = (index + 1) % INTERVAL_COUNT;

    }

    /** The time at a position, from the oldest of the ring. */
    inline function timeAt(position:Int):Float {

        return times[(index - count + position + INTERVAL_COUNT) % INTERVAL_COUNT];

    }

    function measure():Void {

        period = (timeAt(count - 1) - timeAt(0)) / totalBeats;

    }

    /** Whether the last intervals are those of a regular display: finds its period. */
    function settle():Void {

        // The median first, that a missed frame does not move
        var first = count - 1 - SETTLE_COUNT;
        for (i in 0...SETTLE_COUNT) {
            var value = timeAt(first + i + 1) - timeAt(first + i);
            var j = i;
            while (j > 0 && sorted[j - 1] > value) {
                sorted[j] = sorted[j - 1];
                j--;
            }
            sorted[j] = value;
        }
        var median = sorted[SETTLE_COUNT >> 1];

        // Then every interval must be a whole number of them
        var total = 0;
        for (i in 0...SETTLE_COUNT) {
            var passed = Math.round(sorted[i] / median);
            if (passed < 1 || Math.abs(sorted[i] - passed * median) > median * TOLERANCE)
                return;
            total += passed;
        }
        var oldest = timeAt(first);
        var newest = timeAt(count - 1);

        // The ring starts again with what was just measured
        period = (newest - oldest) / total;
        count = 0;
        index = 0;
        totalBeats = 0;
        record(oldest, 0);
        record(newest, total);

    }

}

package;

import clay.DrawableWaitGate;
import clay.FramePacer;

/**
 * Tests of `clay.FramePacer` and `clay.DrawableWaitGate`. Run from the clay folder:
 * `haxe test/test-pacer.hxml` (interpreter), or
 * `haxe test/test-pacer-js.hxml && node test/out/test-pacer.js`.
 *
 * `Sim` is a model of a display and of the native loop: vsyncs every `period`, two
 * drawables (a drawable comes back at the vsync that shows the frame presented before),
 * a compositor that needs `lead` seconds before the vsync, returns that are a little late.
 */
class FramePacerTest {

    static var failures:Int = 0;

    static var checks:Int = 0;

    static inline var P60:Float = 1.0 / 60;

    static inline var P120:Float = 1.0 / 120;

    static function main() {

        testLockAndPeriod();
        testLateReturnsIgnored();
        testPeriodFollowsDisplay();
        testWrongPeriodAtLaunch();
        testWrongPeriodWithHeavierFrames();
        testOverBudgetIsNotASlowerDisplay();
        testDisplaySlowsDown();
        testNominalPeriodChange();
        testInterruptForgetsShortEstimate();
        testNoPacingWhenWaitDidNotBlock();
        testNoPacingAfterIdle();
        testPacingEngagesWhenMarginFits();
        testMarginGrowth();
        testWindowSetting();
        testPacedMissesWidenThenSwitchOff();
        testLongFrameMissBringsNoPenalty();
        testSingleLongFrame();
        testPeriodicLongFrame();
        testLoadingThenFast();
        testGateDropAndResume();
        testGateIsolatedSlowFrame();
        testGateSlowFrameRestartsFastRun();
        testGateBackoff();
        testGateWindow();
        testGateBackoffHeldWhileDropped();
        testWorkNearTheDeadline();
        testCodeWorkKeepsWaitingFirst();
        testNoFlappingAtTheLimit();
        testGateBlockingCheck();
        testOverBudgetFallbackFrameRate();
        testRecordedLight();
        testRecordedHeavy();

        trace('FramePacerTest: ' + checks + ' checks, ' + failures + ' failed');
        #if sys
        Sys.exit(failures > 0 ? 1 : 0);
        #elseif js
        js.Syntax.code("process.exit({0})", failures > 0 ? 1 : 0);
        #end

    }

    static function check(cond:Bool, what:String) {
        checks++;
        if (!cond) {
            failures++;
            trace('FAILED: ' + what);
        }
    }

    static function near(a:Float, b:Float, tolerance:Float):Bool {
        return Math.abs(a - b) <= tolerance;
    }

    static function ms(v:Float):String {
        return Std.string(Math.round(v * 100000) / 100) + ' ms';
    }

/// Pacer alone, synthetic returns

    /** Feeds `count` returns one period apart, each wait having blocked, each frame taking `work`. */
    static function feed(pacer:FramePacer, start:Float, period:Float, count:Int, work:Float, ?late:(i:Int) -> Float):Float {
        var until = 0.0;
        for (i in 0...count) {
            var t = start + i * period + (late != null ? late(i) : 0);
            until = pacer.acquired(t - 0.010, t);
            pacer.frameDone(work, t + work);
        }
        return until;
    }

    static function testLockAndPeriod() {

        var pacer = new FramePacer();
        check(pacer.acquired(0.990, 1.0) == 0, 'first return is not paced');
        pacer.frameDone(0.001, 1.001);
        var firstPaced = -1;
        for (i in 1...40) {
            var t = 1.0 + i * P60;
            var until = pacer.acquired(t - 0.010, t);
            pacer.frameDone(0.001, t + 0.001);
            if (until > 0 && firstPaced < 0) firstPaced = i;
            if (i < FramePacer.PERIOD_MIN_SAMPLES) check(until == 0 && pacer.period == 0, 'no period before ' + FramePacer.PERIOD_MIN_SAMPLES + ' intervals');
        }
        check(near(pacer.period, P60, 0.00001), 'period is the interval of the returns: ' + ms(pacer.period));
        // 9 intervals for the period (the ninth return sets the phase), then 5 consistent returns
        check(firstPaced == FramePacer.PERIOD_MIN_SAMPLES + FramePacer.LOCK_RETURNS, 'paced once locked, at return ' + firstPaced);
        var t = 1.0 + 40 * P60;
        var until = pacer.acquired(t - 0.010, t);
        check(near(until, t + P60 - (0.004 + 2.0 * 0.001), 0.00002), 'sleeps until next vsync minus floor + multiple x work: ' + ms(t + P60 - until));
        check(near(pacer.margin, 0.006, 0.00001), 'margin 6 ms: ' + ms(pacer.margin));

    }

    static function testLateReturnsIgnored() {

        var pacer = new FramePacer();
        // Returns late by 0 to 0.3 ms, one in ten by up to 1 ms (they are never early)
        var seed = 11.0;
        var late = (i:Int) -> {
            seed = (seed * 16807) % 2147483647;
            var r = seed / 2147483647;
            return r < 0.9 ? r * 0.00033 : 0.0003 + (r - 0.9) * 0.007;
        };
        feed(pacer, 1.0, P60, 200, 0.001, late);
        var t = 1.0 + 200 * P60 + 0.001;
        var until = pacer.acquired(t - 0.010, t);
        var vsync = 1.0 + 201 * P60;
        // The target is placed from the true vsync, not from the late return
        check(near(until, vsync - 0.006, 0.0005), 'a late return does not move the phase: off by ' + ms(until - (vsync - 0.006)));
        check(pacer.misses == 0, 'no miss with late returns');
        check(near(pacer.period, P60, 0.0003), 'period with late returns: ' + ms(pacer.period));

    }

    static function testPeriodFollowsDisplay() {

        var pacer = new FramePacer();
        feed(pacer, 1.0, P60, 100, 0.001);
        check(near(pacer.period, P60, 0.00001), '60 Hz first');
        // The display switches to 120 Hz
        var start = 1.0 + 100 * P60;
        feed(pacer, start, P120, 100, 0.001);
        check(near(pacer.period, P120, 0.00001), 'then 120 Hz: ' + ms(pacer.period));
        var t = start + 100 * P120;
        check(pacer.acquired(t - 0.005, t) > 0, 'paced at 120 Hz');

    }

    /** Feeds the returns recorded at the launch of an app whose window is still hidden. Returns the time after. */
    static function feedLaunch(pacer:FramePacer):Float {
        var starts = FramePacerRecorded.LAUNCH_STARTS;
        var returns = FramePacerRecorded.LAUNCH_RETURNS;
        var works = FramePacerRecorded.LAUNCH_WORKS;
        for (i in 0...returns.length) {
            pacer.acquired(starts[i], returns[i]);
            pacer.frameDone(works[i], returns[i] + works[i]);
        }
        return returns[returns.length - 1];
    }

    static function testWrongPeriodAtLaunch() {

        // Recorded: while the window is hidden the waits return about every 8.3 ms on a
        // display in a 60 Hz mode, and the estimate comes out at half the period
        var pacer = new FramePacer();
        pacer.nominalPeriod = P60;
        var last = feedLaunch(pacer);
        check(pacer.period > 0.007 && pacer.period < 0.0095, 'launch: half the period is learned from the hidden window: ' + ms(pacer.period));

        // Then the window is shown: one return per refresh, 3.4 ms of work per frame (within
        // the deadline of the wrong estimate). Every interval looks like a miss
        var corrected = -1;
        for (i in 1...40) {
            var t = last + 0.060 + i * P60;
            pacer.acquired(t - 0.012, t);
            pacer.frameDone(0.0034, t + 0.0034);
            if (corrected < 0 && near(pacer.period, P60, 0.0005)) corrected = i;
        }
        // The first return gives no interval the estimate can be held against
        check(corrected == FramePacer.RELEARN_RETURNS + 1, 'launch: the period is corrected after ' + FramePacer.RELEARN_RETURNS + ' intervals: ' + corrected);
        check(near(pacer.period, P60, 0.00001), 'launch: period of the display: ' + ms(pacer.period));
        check(pacer.misses == 0, 'launch: the intervals of the display were not misses: ' + pacer.misses);
        check(pacer.pacedFrames > 20, 'launch: paced once corrected: ' + pacer.pacedFrames);

        // The same without knowing the period of the display: light frames are enough
        var blind = new FramePacer();
        last = feedLaunch(blind);
        feed(blind, last + 0.060, P60, 40, 0.0034);
        check(near(blind.period, P60, 0.00001), 'launch, display period unknown: corrected by frames within the deadline: ' + ms(blind.period));

    }

    static function testWrongPeriodWithHeavierFrames() {

        // Same launch, then frames of 9 ms: over the deadline of the wrong estimate (about
        // 4 ms), within the deadline of the display (12.67 ms)
        var pacer = new FramePacer();
        pacer.nominalPeriod = P60;
        var last = feedLaunch(pacer);
        feed(pacer, last + 0.060, P60, 12, 0.009);
        check(near(pacer.period, P60, 0.00001), 'launch, 9 ms frames: the display tells late frames from a wrong estimate: ' + ms(pacer.period));
        check(pacer.deadline(P60) > 0.012, 'launch, 9 ms frames: deadline ' + ms(pacer.deadline(P60)));

        // Not when the frames are over the deadline of the display as well
        var heavy = new FramePacer();
        heavy.nominalPeriod = P60;
        last = feedLaunch(heavy);
        var wrong = heavy.period;
        feed(heavy, last + 0.060, P60, 12, 0.014);
        check(heavy.period == wrong, 'launch, 14 ms frames: the estimate is not judged on late frames');
        // The loop stops waiting first with such frames, which forgets that estimate
        heavy.interrupt();
        check(heavy.period == 0 && near(heavy.deadline(P60), P60 - 0.004, 0.00001), 'launch, 14 ms frames: forgotten when the chain of waits breaks');

    }

    static function testOverBudgetIsNotASlowerDisplay() {

        // 20 ms frames at 60 Hz: every return is two periods after the last one
        for (nominal in [P60, 0.0]) {
            var pacer = new FramePacer();
            pacer.nominalPeriod = nominal;
            feed(pacer, 1.0, P60, 60, 0.001);
            var start = 1.0 + 60 * P60;
            for (i in 0...60) {
                var t = start + i * 2 * P60;
                pacer.acquired(t - 0.012, t);
                pacer.frameDone(0.020, t + 0.020);
            }
            check(near(pacer.period, P60, 0.00001), 'over budget: half the rate is not read as a slower display: ' + ms(pacer.period));
            check(pacer.misses >= 58, 'over budget: every frame is a miss: ' + pacer.misses);
            check(pacer.pacedMisses == 0, 'over budget: none is a paced miss');
        }

        // A few misses in a row with light frames (a busy compositor) change nothing either
        var pacer = new FramePacer();
        pacer.nominalPeriod = P60;
        feed(pacer, 1.0, P60, 60, 0.001);
        var t = 1.0 + 59 * P60;
        for (round in 0...10) {
            for (i in 0...FramePacer.RELEARN_RETURNS - 1) {
                t += 2 * P60;
                pacer.acquired(t - 0.012, t);
                pacer.frameDone(0.001, t + 0.001);
            }
            // (far enough apart for the first miss of each run, a paced one, not to switch pacing off)
            for (i in 0...130) {
                t += P60;
                pacer.acquired(t - 0.012, t);
                pacer.frameDone(0.001, t + 0.001);
            }
        }
        check(near(pacer.period, P60, 0.00001), 'misses in short runs do not move the period: ' + ms(pacer.period));
        check(pacer.misses == 10 * (FramePacer.RELEARN_RETURNS - 1), 'and stay misses: ' + pacer.misses);

    }

    static function testDisplaySlowsDown() {

        // An adaptive display goes from 120 Hz to 60 Hz and keeps telling 120 Hz, or tells nothing
        for (nominal in [P120, 0.0]) {
            var label = nominal > 0 ? 'display slows down, told 120 Hz' : 'display slows down, period not told';
            var pacer = new FramePacer();
            pacer.nominalPeriod = nominal;
            feed(pacer, 1.0, P120, 100, 0.001);
            check(near(pacer.period, P120, 0.00001), label + ': 120 Hz first');
            var start = 1.0 + 100 * P120;
            feed(pacer, start, P60, FramePacer.RELEARN_RETURNS, 0.001);
            check(near(pacer.period, P120, 0.00001), label + ': not before ' + FramePacer.RELEARN_RETURNS + ' intervals');
            feed(pacer, start + FramePacer.RELEARN_RETURNS * P60, P60, 1, 0.001);
            check(near(pacer.period, P60, 0.00001), label + ': 60 Hz after them: ' + ms(pacer.period));
            var paced = pacer.pacedFrames;
            feed(pacer, start + (FramePacer.RELEARN_RETURNS + 1) * P60, P60, 60, 0.001);
            check(near(pacer.period, P60, 0.00001) && pacer.pacedFrames - paced > 50, label + ': paced at 60 Hz: ' + (pacer.pacedFrames - paced));
            // And back
            start += (FramePacer.RELEARN_RETURNS + 61) * P60;
            feed(pacer, start, P120, 40, 0.001);
            check(near(pacer.period, P120, 0.00001), label + ': 120 Hz again: ' + ms(pacer.period));
            check(pacer.acquired(start + 40 * P120 - 0.005, start + 40 * P120) > 0, label + ': paced at 120 Hz again');
        }

    }

    static function testNominalPeriodChange() {

        // The window goes from a 60 Hz display to a 120 Hz one, then back
        var pacer = new FramePacer();
        pacer.nominalPeriod = P60;
        feed(pacer, 1.0, P60, 100, 0.001);
        check(near(pacer.period, P60, 0.00001), 'display change: 60 Hz first');
        pacer.nominalPeriod = P60;
        pacer.nominalPeriod = P60 * 1.001;
        check(pacer.period > 0, 'display change: the same period told again keeps the estimate');

        pacer.nominalPeriod = P120;
        check(pacer.period == 0 && pacer.locked == 0, 'display change: the estimate is forgotten');
        var start = 1.0 + 100 * P60;
        feed(pacer, start, P120, FramePacer.PERIOD_MIN_SAMPLES + 1, 0.001);
        check(near(pacer.period, P120, 0.00001), 'display change: 120 Hz after ' + FramePacer.PERIOD_MIN_SAMPLES + ' intervals: ' + ms(pacer.period));
        var paced = pacer.pacedFrames;
        feed(pacer, start + (FramePacer.PERIOD_MIN_SAMPLES + 1) * P120, P120, 30, 0.001);
        check(pacer.pacedFrames - paced >= 30 - FramePacer.LOCK_RETURNS, 'display change: paced at 120 Hz: ' + (pacer.pacedFrames - paced));

        pacer.nominalPeriod = P60;
        check(pacer.period == 0, 'display change back: forgotten again');
        start += (FramePacer.PERIOD_MIN_SAMPLES + 31) * P120;
        paced = pacer.pacedFrames;
        feed(pacer, start, P60, 40, 0.001);
        check(near(pacer.period, P60, 0.00001) && pacer.pacedFrames - paced > 20, 'display change back: 60 Hz, paced: ' + ms(pacer.period));
        check(pacer.misses == 0, 'display change: no miss counted: ' + pacer.misses);

    }

    static function testInterruptForgetsShortEstimate() {

        var pacer = new FramePacer();
        pacer.nominalPeriod = P60;
        feedLaunch(pacer);
        check(pacer.period > 0 && pacer.deadline(P60) < 0.006, 'short estimate: deadline ' + ms(pacer.deadline(P60)));
        pacer.interrupt();
        check(pacer.period == 0, 'short estimate: forgotten when the chain of waits breaks');
        check(near(pacer.deadline(P60), P60 - 0.004, 0.00001), 'short estimate: the deadline is the one of the display again');

        // An estimate the display agrees with, or a longer one, survives
        var fine = new FramePacer();
        fine.nominalPeriod = P60;
        feed(fine, 1.0, P60, 60, 0.001);
        fine.interrupt();
        check(near(fine.period, P60, 0.00001), 'estimate of the display kept through an interruption');
        var slower = new FramePacer();
        slower.nominalPeriod = P120;
        feed(slower, 1.0, P120, 60, 0.001);
        feed(slower, 1.0 + 60 * P120, P60, 20, 0.001);
        slower.interrupt();
        check(near(slower.period, P60, 0.00001), 'estimate longer than the period told kept through an interruption');

    }

    static function testNoPacingWhenWaitDidNotBlock() {

        var pacer = new FramePacer();
        feed(pacer, 1.0, P60, 60, 0.001);
        var t = 1.0 + 60 * P60;
        check(pacer.acquired(t - 0.0001, t) == 0, 'a wait that returned at once gives no vsync signal');
        check(pacer.locked == 0, 'and breaks the lock');
        var unpaced = 0;
        for (i in 1...10) {
            var u = t + i * P60;
            if (pacer.acquired(u - 0.010, u) == 0) unpaced++;
        }
        check(unpaced == FramePacer.LOCK_RETURNS, 'paced again after ' + FramePacer.LOCK_RETURNS + ' consistent returns, not ' + unpaced);

    }

    static function testNoPacingAfterIdle() {

        var pacer = new FramePacer();
        feed(pacer, 1.0, P60, 60, 0.001);
        pacer.interrupt();
        // The loop was idle for a while, at no particular phase
        var t = 1.0 + 60 * P60 + 0.7301;
        var unpaced = 0;
        for (i in 0...12) {
            var u = t + i * P60;
            if (pacer.acquired(u - 0.010, u) == 0) unpaced++;
            pacer.frameDone(0.001, u + 0.001);
        }
        check(unpaced == FramePacer.LOCK_RETURNS, 'frames after idle are not paced until locked: ' + unpaced);
        check(pacer.misses == 0, 'the idle gap is not a miss');
        check(near(pacer.period, P60, 0.00001), 'the period survives idle');

    }

    static function pacedShare(period:Float, work:Float, multiple:Float = 2.0):Float {
        var pacer = new FramePacer();
        pacer.multiple = multiple;
        pacer.nominalPeriod = period;
        feed(pacer, 1.0, period, 200, work);
        return pacer.pacedFrames / 200;
    }

    static function testPacingEngagesWhenMarginFits() {

        // floor 4 ms + 2.0 x work must fit in the period
        check(pacedShare(P60, 0.005) > 0.9, '60 Hz: paced with 5 ms frames (4 + 10 <= 16.7)');
        check(pacedShare(P60, 0.007) == 0, '60 Hz: not paced with 7 ms frames (4 + 14 > 16.7)');
        check(pacedShare(P60, 0.0063) > 0.9, '60 Hz: paced with 6.3 ms frames');
        check(pacedShare(P60, 0.0064) == 0, '60 Hz: not paced with 6.4 ms frames');
        check(pacedShare(P120, 0.002) > 0.9, '120 Hz: paced with 2 ms frames (4 + 4 <= 8.3)');
        check(pacedShare(P120, 0.0025) == 0, '120 Hz: not paced with 2.5 ms frames (4 + 5 > 8.3)');
        check(pacedShare(P60, 0.007, 1.5) > 0.9, 'the multiple applies: 7 ms frames paced at 1.5');

    }

    static function testMarginGrowth() {

        var pacer = new FramePacer();
        feed(pacer, 1.0, P60, 100, 0.001);
        check(near(pacer.margin, 0.006, 0.00001), 'margin 4 + 2 x 1 ms');
        check(pacer.effectiveWindow == 8, 'the window starts at its minimum: ' + pacer.effectiveWindow);
        // One slower frame (within the deadline): up at once
        var t = 1.0 + 100 * P60;
        pacer.acquired(t - 0.010, t);
        pacer.frameDone(0.003, t + 0.003);
        t += P60;
        pacer.acquired(t - 0.010, t);
        pacer.frameDone(0.001, t + 0.001);
        check(near(pacer.margin, 0.010, 0.00001), 'margin up at once: ' + ms(pacer.margin));
        // It stays while the frame is in the window (8 frames)
        feed(pacer, t + P60, P60, 6, 0.001);
        check(near(pacer.margin, 0.010, 0.00001), 'margin kept over the window: ' + ms(pacer.margin));
        // Then down slowly
        feed(pacer, t + 7 * P60, P60, 20, 0.001);
        check(pacer.margin < 0.010 && pacer.margin > 0.008, 'margin goes down slowly: ' + ms(pacer.margin));
        feed(pacer, t + 27 * P60, P60, 400, 0.001);
        check(near(pacer.margin, 0.006, 0.0001), 'margin back: ' + ms(pacer.margin));
        check(pacer.effectiveWindow == 8, 'a slower frame within the deadline does not grow the window');

    }

    static function testWindowSetting() {

        var pacer = new FramePacer();
        pacer.minWindow = 30;
        feed(pacer, 1.0, P60, 100, 0.001);
        var t = 1.0 + 100 * P60;
        pacer.acquired(t - 0.010, t);
        pacer.frameDone(0.003, t + 0.003);
        feed(pacer, t + P60, P60, 25, 0.001);
        check(near(pacer.margin, 0.010, 0.00001), 'minWindow 30: kept for 30 frames');
        feed(pacer, t + 26 * P60, P60, 10, 0.001);
        check(pacer.margin < 0.010, 'minWindow 30: going down after 30 frames');

        // The window never exceeds `window`
        var small = new FramePacer();
        small.window = 4;
        check(small.effectiveWindow == 4, 'window below minWindow: ' + small.effectiveWindow);

    }

/// Model of the display and of the loop

    static function testPacedMissesWidenThenSwitchOff() {

        // The compositor needs 4.5 ms, more than the floor covers with a tiny frame: paced frames miss
        var sim = new Sim(P60);
        sim.lead = 0.0045;
        sim.pacer.floor = 0.003;
        sim.run(40, (_) -> 0.0002);
        check(sim.pacer.pacedMisses >= 1, 'a paced frame missed its vsync');
        check(near(sim.pacer.margin, 0.003 + FramePacer.MISS_WIDEN + 2 * 0.0002, 0.0002) || sim.pacer.offUntil > 0, 'margin widened by 2 ms after the miss: ' + ms(sim.pacer.margin));
        // Wider is enough here (5.4 ms > 4.5 ms): no further miss, pacing goes on
        var before = sim.pacer.pacedMisses;
        var paced = sim.pacer.pacedFrames;
        sim.run(120, (_) -> 0.0002);
        check(sim.pacer.pacedMisses == before, 'no more miss with the wider margin');
        check(sim.pacer.pacedFrames - paced > 100, 'still paced');

        // A lead no widening covers: 3 paced misses within 2 s switch pacing off for 10 s
        var bad = new Sim(P60);
        bad.lead = 0.009;
        bad.pacer.floor = 0.003;
        bad.run(200, (_) -> 0.0002);
        check(bad.pacer.pacedMisses == FramePacer.MISS_LIMIT, 'three paced misses: ' + bad.pacer.pacedMisses);
        check(bad.pacer.offUntil > 0, 'pacing switched off');
        var missesAtOff = bad.pacer.misses;
        var pacedAtOff = bad.pacer.pacedFrames;
        bad.run(400, (_) -> 0.0002);
        check(bad.pacer.pacedFrames == pacedAtOff, 'not paced while off');
        check(bad.pacer.misses == missesAtOff, 'no miss streak persists: ' + (bad.pacer.misses - missesAtOff));
        bad.run(400, (_) -> 0.0002);
        check(bad.pacer.pacedFrames > pacedAtOff, 'pacing tried again after 10 s');

    }

    static function testLongFrameMissBringsNoPenalty() {

        var sim = new Sim(P60);
        sim.run(200, (_) -> 0.002);
        var margin = sim.pacer.margin;
        // Long frames now and then, far enough apart to leave the window in between
        sim.run(1000, (i) -> i % 250 == 100 ? 0.030 : 0.002);
        check(sim.pacer.pacedMisses == 0, 'a long frame is never a paced miss');
        check(sim.pacer.offUntil == 0, 'pacing never switched off');
        sim.run(200, (_) -> 0.002);
        check(near(sim.pacer.margin, margin, 0.00001), 'margin not widened: ' + ms(sim.pacer.margin));

        // Two periods between two returns, after a paced frame
        for (longFrame in [true, false]) {
            var pacer = new FramePacer();
            pacer.nominalPeriod = P60;
            feed(pacer, 1.0, P60, 60, 0.001);
            var t = 1.0 + 60 * P60;
            check(pacer.acquired(t - 0.010, t) > 0, 'paced frame');
            pacer.frameDone(longFrame ? 0.020 : 0.001, t + 0.021);
            t += 2 * P60;
            check(pacer.acquired(t - 0.010, t) == 0, 'no pacing right after a miss');
            pacer.frameDone(0.001, t + 0.001);
            check(pacer.misses == 1, 'two periods between two returns is a miss');
            check(pacer.pacedMisses == (longFrame ? 0 : 1), longFrame ? 'a long frame: not a paced miss' : 'work within the deadline: a paced miss');
            var paced = 0;
            for (i in 1...FramePacer.LOCK_RETURNS + 1) {
                if (pacer.acquired(t + i * P60 - 0.010, t + i * P60) > 0) paced++;
                pacer.frameDone(0.001, t + i * P60 + 0.001);
            }
            if (longFrame) {
                // The long frame is in the window: counted as one period, no pacing
                check(paced == 0 && near(pacer.worstWork, P60, 0.0001), 'the long frame counts as one period: ' + ms(pacer.worstWork));
            }
            else {
                check(paced == 1, 'paced again at the fifth consistent return');
                check(near(pacer.margin, 0.006 + FramePacer.MISS_WIDEN, 0.00001), 'margin widened by 2 ms: ' + ms(pacer.margin));
                feed(pacer, t + 6 * P60, P60, 320, 0.001);
                check(near(pacer.margin, 0.006, 0.00001), 'for 5 s: ' + ms(pacer.margin));
            }
        }

    }



    static function testSingleLongFrame() {

        var sim = new Sim(P60);
        sim.run(300, (_) -> 0.002);
        var margin = sim.pacer.margin;
        check(sim.lastPaced, 'paced before the long frame');
        sim.run(1, (_) -> 0.030);
        var frames = 0;
        var back = -1;
        var waitFirstLost = false;
        while (frames < 400) {
            sim.run(1, (_) -> 0.002);
            frames++;
            if (!sim.gate.waitFirst) waitFirstLost = true;
            if (sim.lastPaced && back < 0) back = frames;
        }
        check(!waitFirstLost && sim.gate.drops == 0, 'wait first kept through one long frame');
        check(sim.pacer.pacedMisses == 0 && sim.pacer.offUntil == 0, 'no penalty');
        check(near(sim.pacer.margin, margin, 0.00001), 'margin as before once back: ' + ms(sim.pacer.margin));
        check(sim.pacer.effectiveWindow == 8, 'the window stays at its minimum: ' + sim.pacer.effectiveWindow);
        // Off while the long frame is in the window (8 frames), engaged again right after
        check(back > 0 && back <= 8 + FramePacer.LOCK_RETURNS, 'pacing back after ' + back + ' frames');
        trace('single 30 ms frame in 2 ms frames: wait first never lost (0 frames), pacing back after ' + back + ' frames');

    }

    static function testPeriodicLongFrame() {

        var sim = new Sim(P60);
        // (one long frame in the window of the gate: with its default of 120 frames these
        // are four, and wait first is dropped, see `testGateWindow`)
        sim.gate.window = 30;
        sim.run(300, (_) -> 0.002);
        var paced = 0;
        var waitFirstFrames = 0;
        var windows:Array<Int> = [];
        var engaged = 0;
        var wasPaced = true;
        var pacedLate = 0;
        // A 30 ms frame every 30 frames, for 20 seconds
        for (i in 0...1200) {
            var long = i % 30 == 0;
            sim.run(1, (_) -> long ? 0.030 : 0.002);
            if (sim.lastWaitedFirst) waitFirstFrames++;
            if (sim.lastPaced) {
                paced++;
                if (i >= 120) pacedLate++;
                if (!wasPaced) engaged++;
            }
            wasPaced = sim.lastPaced;
            var w = sim.pacer.effectiveWindow;
            if (windows.length == 0 || windows[windows.length - 1] != w) windows.push(w);
        }
        check(windows.join(',') == '8,16,32', 'the window grows until pacing stops being tried: ' + windows.join(','));
        check(pacedLate == 0, 'pacing settles off, no oscillation: ' + pacedLate + ' paced frames after the first 2 s');
        check(engaged <= 3, 'pacing engaged again ' + engaged + ' times in all');
        check(sim.gate.drops == 0 && waitFirstFrames == 1200, 'wait first stays on: ' + waitFirstFrames + ' / 1200');
        check(sim.pacer.pacedMisses == 0 && sim.pacer.offUntil == 0, 'no penalty accumulates');
        trace('30 ms frame every 30 frames: window ' + windows.join(' > ') + ', paced ' + paced + ' / 1200 frames (none after the first 2 s), wait first on 1200 / 1200');

        // The long frames stop: pacing is back after the window, and the window halves every 5 s
        var back = -1;
        var atMinimum = -1;
        for (i in 0...900) {
            sim.run(1, (_) -> 0.002);
            if (sim.lastPaced && back < 0) back = i + 1;
            if (sim.pacer.effectiveWindow == 8 && atMinimum < 0) atMinimum = i + 1;
        }
        check(back > 0 && back <= 32 + FramePacer.LOCK_RETURNS, 'pacing back ' + back + ' frames after the long frames stopped');
        check(atMinimum > 500 && atMinimum <= 620, 'window back to 8 after two calm periods of 5 s: ' + atMinimum + ' frames');
        check(sim.lastPaced && near(sim.pacer.margin, 0.008, 0.0001), 'pacing at its best again: margin ' + ms(sim.pacer.margin));
        trace('then 2 ms frames only: pacing back after ' + back + ' frames, window back to 8 after ' + atMinimum + ' frames');

    }

    static function testLoadingThenFast() {

        var sim = new Sim(P60);
        sim.run(300, (_) -> 0.002);
        var droppedAt = -1;
        for (i in 0...40) {
            sim.run(1, (_) -> 0.100);
            if (!sim.gate.waitFirst && droppedAt < 0) droppedAt = i + 1;
        }
        check(droppedAt == 3, 'loading: wait first dropped at the third long frame: ' + droppedAt);
        var waitFirstBack = -1;
        var pacingBack = -1;
        for (i in 0...400) {
            sim.run(1, (_) -> 0.002);
            if (sim.lastWaitedFirst && waitFirstBack < 0) waitFirstBack = i + 1;
            if (sim.lastPaced && pacingBack < 0) pacingBack = i + 1;
        }
        // 60 calm frames resume it, the frame after is the first to wait first
        check(waitFirstBack == sim.gate.fastFrames + 1 && waitFirstBack == 61, 'loading: wait first back after ' + waitFirstBack + ' frames');
        check(sim.gate.backoff == 0, 'loading: no backoff');
        // Pacing: the long frames are out of its window by then, it needs its lock
        check(pacingBack > waitFirstBack && pacingBack <= waitFirstBack + 8 + FramePacer.LOCK_RETURNS, 'loading: pacing back after ' + pacingBack + ' frames');
        check(sim.pacer.pacedMisses == 0 && sim.pacer.offUntil == 0, 'loading: no penalty');
        check(sim.pacer.effectiveWindow == 8, 'loading: the window stays at its minimum: ' + sim.pacer.effectiveWindow);
        trace('loading (40 frames of 100 ms) then 2 ms frames: wait first back after ' + waitFirstBack + ' frames, pacing back after ' + pacingBack + ' frames');

    }

/// Gate alone

    /** Feeds frames of `work` to a gate, one period apart. Returns the time after. */
    static function gateFeed(gate:DrawableWaitGate, now:Float, period:Float, floor:Float, count:Int, work:Float):Float {
        for (i in 0...count) {
            now += Math.max(period, work);
            gate.frameDone(work, period - floor, period, now);
        }
        return now;
    }

    static function gateCase(period:Float, slow:Float, close:Float, between:Float, calm:Float, label:String) {

        var floor = 0.004;
        var gate = new DrawableWaitGate();
        var now = gateFeed(gate, 1.0, period, floor, 2, slow);
        check(gate.waitFirst, label + ': two slow frames do not drop');
        now = gateFeed(gate, now, period, floor, 1, slow);
        check(!gate.waitFirst, label + ': three ' + ms(slow) + ' frames in a row drop');
        now = gateFeed(gate, now, period, floor, gate.fastFrames - 1, calm);
        check(!gate.waitFirst, label + ': 59 calm frames do not resume');
        now = gateFeed(gate, now, period, floor, 1, calm);
        check(gate.waitFirst && gate.fastFrames == 60, label + ': 60 frames of ' + ms(calm) + ' resume');

        var steady = new DrawableWaitGate();
        gateFeed(steady, 1.0, period, floor, 2000, calm);
        check(steady.waitFirst && steady.drops == 0, label + ': ' + ms(calm) + ' frames never drop');

        // Within the deadline, but close to it: they drop as well
        var near = new DrawableWaitGate();
        now = gateFeed(near, 1.0, period, floor, 2, close);
        check(near.waitFirst, label + ': two frames close to the deadline do not drop');
        now = gateFeed(near, now, period, floor, 1, close);
        check(!near.waitFirst, label + ': three frames of ' + ms(close) + ' drop');

        // Neither close to the deadline nor calm: the state stays what it is
        var kept = new DrawableWaitGate();
        now = gateFeed(kept, 1.0, period, floor, 2000, between);
        check(kept.waitFirst && kept.drops == 0, label + ': ' + ms(between) + ' frames do not drop');
        now = gateFeed(kept, now, period, floor, 3, slow);
        now = gateFeed(kept, now, period, floor, 2000, between);
        check(!kept.waitFirst && kept.resumes == 0, label + ': and do not resume');

    }

    static function testGateDropAndResume() {

        // Deadline = period - floor: 12.67 ms at 60 Hz, 4.33 ms at 120 Hz. Close to it
        // over 90 % of it (11.4 ms, 3.9 ms), calm within 80 % of it (10.13 ms, 3.47 ms)
        gateCase(P60, 0.013, 0.012, 0.011, 0.010, '60 Hz');
        gateCase(P60, 0.0127, 0.0115, 0.0113, 0.0101, '60 Hz, at the limits');
        gateCase(P120, 0.005, 0.0042, 0.0037, 0.003, '120 Hz');
        gateCase(P120, 0.0044, 0.00395, 0.00385, 0.00345, '120 Hz, at the limits');

        var gate = new DrawableWaitGate();
        gate.slowFrames = 5;
        gate.fastFrames = 2;
        var now = gateFeed(gate, 1.0, P60, 0.004, 4, 0.020);
        check(gate.waitFirst, 'slowFrames setting: 4 of 5');
        now = gateFeed(gate, now, P60, 0.004, 1, 0.020);
        check(!gate.waitFirst, 'slowFrames setting: 5 of 5');
        now = gateFeed(gate, now, P60, 0.004, 2, 0.001);
        check(gate.waitFirst, 'fastFrames setting: 2');

        // nearShare and calmShare at 1: the deadline itself, as one threshold
        var plain = new DrawableWaitGate();
        plain.nearShare = 1.0;
        plain.calmShare = 1.0;
        plain.fastFrames = 8;
        now = gateFeed(plain, 1.0, P60, 0.004, 2000, 0.0126);
        check(plain.waitFirst, 'shares at 1: 12.6 ms frames do not drop');
        now = gateFeed(plain, now, P60, 0.004, 3, 0.0127);
        check(!plain.waitFirst, 'shares at 1: three 12.7 ms frames drop');
        now = gateFeed(plain, now, P60, 0.004, 8, 0.0126);
        check(plain.waitFirst, 'shares at 1: eight 12.6 ms frames resume');

    }

    static function testGateIsolatedSlowFrame() {

        // Two slow frames in a row now and then, never three in the window of 120 frames
        var gate = new DrawableWaitGate();
        var now = 1.0;
        for (i in 0...50) {
            now = gateFeed(gate, now, P60, 0.004, 120, 0.002);
            now = gateFeed(gate, now, P60, 0.004, 2, 0.050);
        }
        check(gate.waitFirst && gate.drops == 0, 'one or two slow frames now and then never drop');

        // With a window of 20 frames, the same every 20 frames
        var narrow = new DrawableWaitGate();
        narrow.window = 20;
        now = 1.0;
        for (i in 0...50) {
            now = gateFeed(narrow, now, P60, 0.004, 20, 0.002);
            now = gateFeed(narrow, now, P60, 0.004, 2, 0.050);
        }
        check(narrow.waitFirst && narrow.drops == 0, 'window setting: two slow frames every 22 frames never drop with a window of 20');

    }

    static function testGateSlowFrameRestartsFastRun() {

        var gate = new DrawableWaitGate();
        gate.fastFrames = 8;
        var now = gateFeed(gate, 1.0, P60, 0.004, 3, 0.020);
        check(!gate.waitFirst, 'dropped');
        now = gateFeed(gate, now, P60, 0.004, 7, 0.002);
        now = gateFeed(gate, now, P60, 0.004, 1, 0.020);
        now = gateFeed(gate, now, P60, 0.004, 7, 0.002);
        check(!gate.waitFirst, 'a slow frame during the fast run restarts the count');
        now = gateFeed(gate, now, P60, 0.004, 1, 0.002);
        check(gate.waitFirst, 'resumed after 8 in a row');

        // So does a frame within the deadline that is not calm (over 80 % of 12.67 ms)
        var other = new DrawableWaitGate();
        other.fastFrames = 8;
        now = gateFeed(other, 1.0, P60, 0.004, 3, 0.020);
        now = gateFeed(other, now, P60, 0.004, 7, 0.002);
        now = gateFeed(other, now, P60, 0.004, 1, 0.0105);
        now = gateFeed(other, now, P60, 0.004, 7, 0.002);
        check(!other.waitFirst, 'a frame that is not calm during the fast run restarts the count');
        now = gateFeed(other, now, P60, 0.004, 1, 0.002);
        check(other.waitFirst, 'resumed after 8 calm frames in a row');

    }

    static function testGateBackoff() {

        var gate = new DrawableWaitGate();
        gate.fastFrames = 8;
        var now = 1.0;
        var runs:Array<Int> = [];
        // An app at the limit of its budget: slow as soon as it waits first again
        for (cycle in 0...8) {
            now = gateFeed(gate, now, P60, 0.004, 3, 0.020);
            check(!gate.waitFirst, 'cycle ' + cycle + ': dropped');
            var run = 0;
            while (!gate.waitFirst && run < 1000) {
                now = gateFeed(gate, now, P60, 0.004, 1, 0.002);
                run++;
            }
            runs.push(run);
        }
        check(runs.join(',') == '8,16,32,64,120,120,120,120', 'the run needed doubles up to 2 s of frames: ' + runs.join(','));

        // Calm: it halves after each 5 s of waiting first without a drop
        now = gateFeed(gate, now, P60, 0.004, 290, 0.002);
        check(gate.requiredRun(P60) == 120, 'still at the cap before 5 s: ' + gate.requiredRun(P60));
        now = gateFeed(gate, now, P60, 0.004, 20, 0.002);
        check(gate.requiredRun(P60) == 64, 'halved after 5 s: ' + gate.requiredRun(P60));
        now = gateFeed(gate, now, P60, 0.004, 4 * 300 + 10, 0.002);
        check(gate.requiredRun(P60) == 8 && gate.backoff == 0, 'back to 8 after a calm period: ' + gate.requiredRun(P60));

        // The cap is in seconds: twice as many frames at 120 Hz
        var fast = new DrawableWaitGate();
        fast.fastFrames = 8;
        now = 1.0;
        for (cycle in 0...8) {
            now = gateFeed(fast, now, P120, 0.004, 3, 0.010);
            while (!fast.waitFirst) now = gateFeed(fast, now, P120, 0.004, 1, 0.001);
        }
        check(fast.requiredRun(P120) == 240, 'the cap is in seconds: 240 frames at 120 Hz: ' + fast.requiredRun(P120));

        // A drop long after a resume is not flapping
        var calm = new DrawableWaitGate();
        now = gateFeed(calm, 1.0, P60, 0.004, 3, 0.020);
        now = gateFeed(calm, now, P60, 0.004, 60 + 100, 0.002);
        now = gateFeed(calm, now, P60, 0.004, 3, 0.020);
        check(!calm.waitFirst && calm.drops == 2 && calm.backoff == 0, 'a drop more than 1 s after the resume does not double');

        // backoffCap setting
        var capped = new DrawableWaitGate();
        capped.fastFrames = 8;
        capped.backoffCap = 0.5;
        now = 1.0;
        for (cycle in 0...6) {
            now = gateFeed(capped, now, P60, 0.004, 3, 0.020);
            while (!capped.waitFirst) now = gateFeed(capped, now, P60, 0.004, 1, 0.002);
        }
        check(capped.requiredRun(P60) == 30, 'backoffCap 0.5 s: 30 frames at 60 Hz: ' + capped.requiredRun(P60));

    }

    static function testGateWindow() {

        // Slow frames that are never two in a row: the third within 120 frames drops
        var gate = new DrawableWaitGate();
        var now = 1.0;
        var droppedAt = -1;
        for (i in 0...300) {
            now = gateFeed(gate, now, P60, 0.004, 1, i % 30 == 0 ? 0.030 : 0.002);
            if (!gate.waitFirst && droppedAt < 0) droppedAt = i;
        }
        check(droppedAt == 60, 'a slow frame every 30 frames: dropped at the third: ' + droppedAt);
        check(gate.drops == 1 && gate.resumes == 0, 'and not resumed while they go on: ' + gate.drops + ' drops, ' + gate.resumes + ' resumes');

        // Two in any 120 frames are not enough
        var rare = new DrawableWaitGate();
        now = 1.0;
        for (i in 0...3000) now = gateFeed(rare, now, P60, 0.004, 1, i % 61 == 0 ? 0.030 : 0.002);
        check(rare.waitFirst && rare.drops == 0, 'a slow frame every 61 frames never drops');

        // The window starts again when waiting first resumes: the frames from before the drop do not count
        var again = new DrawableWaitGate();
        now = gateFeed(again, 1.0, P60, 0.004, 3, 0.020);
        now = gateFeed(again, now, P60, 0.004, 60, 0.002);
        check(again.waitFirst, 'resumed');
        now = gateFeed(again, now, P60, 0.004, 2, 0.020);
        check(again.waitFirst, 'two slow frames after a resume do not drop');

    }

    static function testGateBackoffHeldWhileDropped() {

        // Dropped twice in a row less than a second after a resume: the run needed is at its cap
        var gate = new DrawableWaitGate();
        var now = 1.0;
        for (cycle in 0...3) {
            now = gateFeed(gate, now, P60, 0.004, 3, 0.020);
            if (cycle < 2) while (!gate.waitFirst) now = gateFeed(gate, now, P60, 0.004, 1, 0.002);
        }
        check(!gate.waitFirst && gate.requiredRun(P60) == 120, 'run needed at its cap: ' + gate.requiredRun(P60));
        // A minute without waiting first, frames close to the deadline: nothing is forgotten
        now = gateFeed(gate, now, P60, 0.004, 3600, 0.012);
        check(!gate.waitFirst && gate.requiredRun(P60) == 120, 'the backoff does not go down while frames do not wait first: ' + gate.requiredRun(P60));
        now = gateFeed(gate, now, P60, 0.004, 119, 0.002);
        check(!gate.waitFirst, '119 calm frames do not resume');
        now = gateFeed(gate, now, P60, 0.004, 1, 0.002);
        check(gate.waitFirst, '120 do');
        // It goes down while waiting first holds
        now = gateFeed(gate, now, P60, 0.004, 310, 0.002);
        check(gate.requiredRun(P60) == 60 && gate.backoff == 0, 'back to 60 after 5 s of waiting first: ' + gate.requiredRun(P60));

    }

    static function testWorkNearTheDeadline() {

        // Recorded: an editor playing an animation, 8 to 14 ms of work per frame at 60 Hz,
        // one frame in ten over 11.4 ms. The compositor of the model needs 4.5 ms, which
        // makes a frame that waited first miss its vsync from 12.2 ms of work (measured:
        // half of them miss at 12.4 ms)
        var works = FramePacerRecorded.ANIMATION_WORKS;
        var sim = new Sim(P60);
        sim.lead = 0.0045;
        sim.run(120, (_) -> 0.002);
        var before = sim.skipped;
        check(before == 0, 'near the deadline: no vsync skipped with 2 ms frames');
        var droppedAt = -1;
        var skippedBeforeDrop = 0;
        // 40 seconds: the recording four times
        for (i in 0...4 * works.length) {
            sim.run(1, (_) -> works[i % works.length]);
            if (!sim.gate.waitFirst && droppedAt < 0) {
                droppedAt = i + 1;
                skippedBeforeDrop = sim.skipped - before;
            }
        }
        var skipped = sim.skipped - before;
        check(droppedAt > 0 && droppedAt <= 120, 'near the deadline: wait first dropped within 2 s: frame ' + droppedAt);
        check(sim.gate.drops == 1 && sim.gate.resumes == 0, 'near the deadline: dropped once and for all: ' + sim.gate.drops + ' drops, ' + sim.gate.resumes + ' resumes');
        // (the three frames that drop, and the first heavy frame, paced on the 2 ms frames before it)
        check(skippedBeforeDrop <= 4, 'near the deadline: at most four vsyncs skipped before the drop: ' + skippedBeforeDrop);
        check(skipped - skippedBeforeDrop <= 2, 'near the deadline: next to none skipped once dropped: ' + (skipped - skippedBeforeDrop) + ' in ' + (4 * works.length) + ' frames');

        // The same frames made to wait first all along skip a vsync every few dozen frames
        var forced = new Sim(P60);
        forced.lead = 0.0045;
        forced.gate.slowFrames = 1000000;
        forced.run(120, (_) -> 0.002);
        for (i in 0...4 * works.length) forced.run(1, (_) -> works[i % works.length]);
        check(forced.skipped > 20 * (skipped > 0 ? skipped : 1), 'near the deadline: waiting first all along skips ' + forced.skipped + ' vsyncs');

        // The rule before this one (three frames over the deadline in a row, eight within
        // it to resume) kept waiting first on these frames
        var old = new Sim(P60);
        old.lead = 0.0045;
        old.gate.window = 3;
        old.gate.nearShare = 1.0;
        old.gate.calmShare = 1.0;
        old.gate.fastFrames = 8;
        old.run(120, (_) -> 0.002);
        var waitedFirst = 0;
        for (i in 0...4 * works.length) {
            old.run(1, (_) -> works[i % works.length]);
            if (old.lastWaitedFirst) waitedFirst++;
        }
        check(old.skipped > 10 * (skipped > 0 ? skipped : 1), 'near the deadline: three in a row skipped ' + old.skipped + ' vsyncs');
        trace('recorded animation frames (8 to 14 ms): ' + skipped + ' vsyncs skipped in ' + (4 * works.length) + ' frames, wait first dropped at frame ' + droppedAt
            + ' (' + forced.skipped + ' when waiting first all along, ' + old.skipped + ' with three in a row, which waited first on ' + waitedFirst + ' frames)');

        // The animation stops: light frames wait first again after a second
        var back = -1;
        for (i in 0...200) {
            sim.run(1, (_) -> 0.003);
            if (sim.lastWaitedFirst && back < 0) back = i + 1;
        }
        // (the last frames of the recording may be calm already)
        check(back > 30 && back <= sim.gate.fastFrames + 1, 'near the deadline: wait first back ' + back + ' frames after the load went away');

    }

    static function testCodeWorkKeepsWaitingFirst() {

        // Recorded: the same editor redrawing a code view, 3.5 ms per frame with a few
        // frames of 9 to 13 ms. After the launch that learned half the period
        var works = FramePacerRecorded.CODE_WORKS;
        var sim = new Sim(P60);
        sim.lead = 0.0045;
        feedLaunch(sim.pacer);
        sim.now = FramePacerRecorded.LAUNCH_RETURNS[FramePacerRecorded.LAUNCH_RETURNS.length - 1] + 0.3;
        sim.run(60, (_) -> 0.0034);
        check(near(sim.pacer.period, P60, 0.0001), 'code: period of the display: ' + ms(sim.pacer.period));
        var misses = sim.pacer.misses;
        var paced = sim.pacer.pacedFrames;
        var skipped = sim.skipped;
        var waitedFirst = 0;
        for (i in 0...3 * works.length) {
            sim.run(1, (_) -> works[i % works.length]);
            if (sim.lastWaitedFirst) waitedFirst++;
        }
        check(sim.gate.drops == 0 && waitedFirst == 3 * works.length, 'code: every frame waits first: ' + waitedFirst + ' / ' + (3 * works.length));
        // (a frame over 6.3 ms stops the pacing while it is in the window: 9 of them in the recording)
        check(sim.pacer.pacedFrames - paced > 0.25 * 3 * works.length, 'code: frames are paced: ' + (sim.pacer.pacedFrames - paced));
        check(sim.pacer.misses - misses <= 6 && sim.pacer.pacedMisses == 0, 'code: misses on the long frames only: ' + (sim.pacer.misses - misses));
        trace('recorded code frames (3.5 ms): paced ' + (sim.pacer.pacedFrames - paced) + ' / ' + (3 * works.length) + ', misses ' + (sim.pacer.misses - misses)
            + ', vsyncs skipped ' + (sim.skipped - skipped));

    }

    static function testNoFlappingAtTheLimit() {

        // Calm for 70 frames, then three frames close to the deadline, for two minutes:
        // each calm stretch is long enough to resume, each burst drops again
        var sim = new Sim(P60);
        sim.lead = 0.0045;
        sim.run(120, (_) -> 0.002);
        var drops:Array<Int> = [];
        for (second in 0...120) {
            var before = sim.gate.drops;
            for (i in 0...60) {
                var frame = second * 60 + i;
                sim.run(1, (_) -> frame % 73 < 3 ? 0.0125 : 0.006);
            }
            drops.push(sim.gate.drops - before);
        }
        var late = 0;
        for (second in 10...120) late += drops[second];
        check(sim.gate.drops >= 2 && sim.gate.drops <= 3, 'at the limit: dropped ' + sim.gate.drops + ' times in two minutes');
        check(late == 0, 'at the limit: settled in the fallback after the first seconds: ' + late + ' drops later');
        check(!sim.gate.waitFirst && sim.gate.requiredRun(P60) == 120, 'at the limit: the run needed stays at its cap: ' + sim.gate.requiredRun(P60));

    }

    static function testGateBlockingCheck() {

        var gate = new DrawableWaitGate();
        for (i in 0...119) gate.waitDone(false, true);
        check(!gate.disabled, 'not judged before 120 frames');
        gate.waitDone(false, true);
        check(gate.disabled && !gate.active, 'a wait that never blocks switches wait first off for the session');

        var fine = new DrawableWaitGate();
        for (i in 0...1200) fine.waitDone(i % 50 != 0, true);
        check(!fine.disabled, 'a wait that blocks keeps it on');

        var hidden = new DrawableWaitGate();
        for (i in 0...1200) hidden.waitDone(false, false);
        check(!hidden.disabled, 'waits that were not expected to block are not counted');

        var slow = new DrawableWaitGate();
        var now = 1.0;
        for (i in 0...600) {
            // Two slow frames then a fast one, for ever: never dropped, and the waits after a slow frame do not block
            var work = i % 3 == 2 ? 0.002 : 0.030;
            now += 0.034;
            slow.frameDone(work, P60 - 0.004, P60, now);
            slow.waitDone(i % 3 == 2, true);
        }
        check(!slow.disabled, 'waits after a slow frame are not counted');

    }

    static function testOverBudgetFallbackFrameRate() {

        // 20 ms of work per frame at 60 Hz (measured: 29.9 fps waiting first, 49.7 without)
        var sim = new Sim(P60);
        sim.run(100, (_) -> 0.002);
        var t0 = sim.now;
        sim.run(500, (_) -> 0.020);
        var fps = 500 / (sim.now - t0);
        check(sim.gate.drops == 1 && !sim.gate.waitFirst, 'over budget: wait first dropped once and for all');
        check(fps > 48, 'over budget: the loop runs at the rate of the work, not at 30 fps: ' + Math.round(fps * 10) / 10);

        var forced = new Sim(P60);
        forced.gate.slowFrames = 1000000;
        forced.run(100, (_) -> 0.002);
        t0 = forced.now;
        forced.run(500, (_) -> 0.020);
        var forcedFps = 500 / (forced.now - t0);
        check(near(forcedFps, 30, 0.5), 'the model shows the 30 fps without the fallback: ' + Math.round(forcedFps * 10) / 10);
        trace('20 ms frames at 60 Hz: ' + Math.round(fps * 10) / 10 + ' fps with the fallback, ' + Math.round(forcedFps * 10) / 10 + ' without');

    }

/// Recorded returns

    static function testRecordedLight() {

        var frames = FramePacerRecorded.LIGHT_FRAMES;
        var returns = FramePacerRecorded.LIGHT_RETURNS;
        var works = FramePacerRecorded.LIGHT_WORKS;
        var pacer = new FramePacer();
        pacer.nominalPeriod = P60;
        var real = 0;
        var paced = 0;
        var safe = 0;
        var judged = 0;
        var worstLead = 1.0;
        for (i in 0...frames.length) {
            if (i > 0) {
                // The recording has gaps (8 frames logged after each key): the frames in
                // between are placed evenly, the recorded ones keep their real times
                var gap = frames[i] - frames[i - 1];
                for (k in 1...gap) {
                    var t = returns[i - 1] + (returns[i] - returns[i - 1]) * k / gap;
                    pacer.acquired(t - 0.010, t);
                    pacer.frameDone(0.0005, t + 0.0005);
                }
            }
            var contiguous = i > 0 && frames[i] == frames[i - 1] + 1;
            var waitStart = contiguous ? returns[i - 1] + works[i - 1] : returns[i] - 0.010;
            var until = pacer.acquired(waitStart, returns[i]);
            pacer.frameDone(works[i], returns[i] + works[i]);
            real++;
            if (until > 0) {
                paced++;
                if (i + 1 < frames.length && frames[i + 1] == frames[i] + 1) {
                    // Where the real next return came, against the time the pacer would have slept until
                    judged++;
                    var lead = returns[i + 1] - until;
                    if (lead < worstLead) worstLead = lead;
                    if (lead >= pacer.margin - 0.0005) safe++;
                }
            }
        }
        check(near(pacer.period, P60, 0.0001), 'recorded: period ' + ms(pacer.period));
        check(paced > 0.75 * real, 'recorded: locked and paced on most frames: ' + paced + ' / ' + real);
        check(safe >= 0.98 * judged, 'recorded: the next return is a margin after the target: ' + safe + ' / ' + judged);
        check(worstLead > 0.003, 'recorded: worst lead ' + ms(worstLead));
        check(pacer.pacedMisses == 0, 'recorded: no paced miss (the recording was not paced)');
        trace('recorded light frames: period ' + ms(pacer.period) + ', paced ' + paced + ' / ' + real + ', margin ' + ms(pacer.margin) + ', worst lead ' + ms(worstLead) + ', misses seen ' + pacer.misses);

    }

    static function testRecordedHeavy() {

        // Every frame takes 20 ms: the returns are 33 ms apart (half the display rate)
        var frames = FramePacerRecorded.HEAVY_FRAMES;
        var returns = FramePacerRecorded.HEAVY_RETURNS;
        var works = FramePacerRecorded.HEAVY_WORKS;
        var pacer = new FramePacer();
        pacer.nominalPeriod = P60;
        var gate = new DrawableWaitGate();
        var droppedAt = -1;
        var paced = 0;
        for (i in 0...frames.length) {
            var waitStart = i > 0 ? returns[i - 1] + works[i - 1] : returns[i] - 0.010;
            if (pacer.acquired(waitStart, returns[i]) > 0) paced++;
            pacer.frameDone(works[i], returns[i] + works[i]);
            gate.frameDone(works[i], pacer.deadline(P60), pacer.period > 0 ? pacer.period : P60, returns[i] + works[i]);
            if (!gate.waitFirst && droppedAt < 0) droppedAt = i + 1;
        }
        check(droppedAt == 3, 'recorded heavy: wait first dropped at frame ' + droppedAt);
        check(paced == 0, 'recorded heavy: never paced');
        check(pacer.period == 0, 'recorded heavy: half rate is not read as a 30 Hz display: ' + ms(pacer.period));

    }

}

/**
 * Model of a display with two drawables and of the native loop that waits for its drawable
 * first, as `clay.sdl.SDLRuntime` drives `FramePacer` and `DrawableWaitGate`.
 */
class Sim {

    public var period:Float;

    /** Time the compositor needs before a vsync to show a frame at that vsync. */
    public var lead:Float = 0.002;

    public var pacer = new FramePacer();

    public var gate = new DrawableWaitGate();

    public var now:Float = 1.0;

    /** The last frame slept for its pacing. */
    public var lastPaced:Bool = false;

    /** The last frame waited for its drawable first. */
    public var lastWaitedFirst:Bool = false;

    /** Vsync at which the frame presented last is shown: its drawable is free again then. */
    var shownAt:Float = 0;

    /** Vsyncs that showed no new frame between two frames shown (the image before stayed). */
    public var skipped:Int = 0;

    var frame:Int = 0;

    var seed:Float = 7;

    public function new(period:Float) {
        this.period = period;
        pacer.nominalPeriod = period;
    }

    function random():Float {
        seed = (seed * 16807) % 2147483647;
        return seed / 2147483647;
    }

    /** Lateness of a return: 0 to 0.3 ms, now and then up to 1 ms. Never early. */
    function late():Float {
        var r = random();
        return r < 0.95 ? r * 0.0003 : 0.0003 + (r - 0.95) * 0.014;
    }

    function waitDrawable():Void {
        if (now < shownAt) now = shownAt + late();
    }

    public function run(count:Int, work:(i:Int) -> Float):Void {

        for (i in 0...count) {
            var w = work(frame++);
            lastPaced = false;
            lastWaitedFirst = false;
            if (gate.active) {
                lastWaitedFirst = true;
                var start = now;
                waitDrawable();
                gate.waitDone(now - start > FramePacer.BLOCKED_WAIT, true);
                var until = pacer.acquired(start, now);
                if (until > now) {
                    // The sleep overshoots a little
                    now = until + 0.00005;
                    lastPaced = true;
                }
                now += w;
            }
            else {
                pacer.interrupt();
                // The wait lands in the first draw call, after the update (most of the work)
                now += w * 0.9;
                waitDrawable();
                now += w * 0.1;
            }
            // Present: shown at the first vsync that is at least `lead` away
            var shownBefore = shownAt;
            shownAt = Math.fceil((now + lead) / period) * period;
            if (shownBefore > 0) skipped += Math.round((shownAt - shownBefore) / period) - 1;
            pacer.frameDone(w, now);
            gate.frameDone(w, pacer.deadline(period), pacer.period > 0 ? pacer.period : period, now);
        }

    }

}

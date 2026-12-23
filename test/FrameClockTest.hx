package;

import clay.FrameClock;

/**
 * Tests of `clay.FrameClock`. Run from the clay folder:
 * `haxe test/test-clock.hxml` (interpreter), or `haxe test/test-clock-js.hxml && node test/out/test-clock.js`.
 */
class FrameClockTest {

    static var failures:Int = 0;

    static var checks:Int = 0;

    static var seed:Float = 1;

    /**
     * Times of 301 animation frames in a row (milliseconds), recorded in Chrome on macOS, in a
     * window shown on a 60 Hz display, while the app drew every frame and missed none.
     */
    static final RECORDED:Array<Float> = [
        0, 18.6, 35.3, 50.2, 66.6, 83.4, 100, 118.6, 135.2, 150.8, 166.9, 184.7, 201.9, 216.8, 234.7, 251.9, 266.8, 283.3, 300, 318.6,
        333.4, 351.9, 366.7, 385.2, 401.9, 418.5, 434.5, 451.7, 467.1, 484.2, 500, 518.6, 535.2, 549.9, 566.6, 583.4, 599.9, 618.6, 633.4, 649.9,
        668.6, 683.4, 701.9, 718.1, 734.7, 751.9, 768.6, 784.6, 800, 816.7, 835.2, 850, 868.6, 883.6, 901.9, 917.5, 935.3, 951.9, 966.7, 985.2,
        1000, 1016.6, 1034.1, 1051.9, 1066.8, 1084.7, 1101.9, 1116.7, 1135.3, 1150, 1168.6, 1183.4, 1201.8, 1218.5, 1235.3, 1251.9, 1266.7, 1285.3, 1300, 1318.5,
        1335.3, 1351.9, 1367.2, 1383.3, 1400.1, 1416.7, 1434.8, 1451.9, 1468.6, 1485.2, 1501.9, 1518.6, 1533.4, 1551.9, 1566.7, 1585.2, 1600.1, 1617.2, 1635.2, 1651.8,
        1667.1, 1684.6, 1701.9, 1717.3, 1734.7, 1749.9, 1767.1, 1785.2, 1800, 1818, 1835.2, 1850.6, 1868.6, 1884.7, 1901.9, 1918.6, 1935.2, 1949.9, 1968.6, 1985.2,
        2001.9, 2018.2, 2035.2, 2050.5, 2068.6, 2083.4, 2100, 2116.7, 2135.2, 2151.7, 2168.6, 2185.2, 2201.9, 2218.6, 2233.4, 2251.9, 2267.1, 2283.4, 2301.9, 2316.6,
        2335, 2350.4, 2368.6, 2383.3, 2401.9, 2418.5, 2435.2, 2451.9, 2466.7, 2483.5, 2500, 2518.6, 2533.3, 2551.9, 2568.6, 2584.4, 2601.1, 2618, 2633.5, 2650.1,
        2668.6, 2685.2, 2700.2, 2717.6, 2733.3, 2749.9, 2767, 2784.6, 2801.9, 2817.2, 2835.3, 2850.6, 2868.5, 2885.2, 2900, 2917.4, 2935.2, 2951.9, 2968.5, 2983.4,
        3001.9, 3016.7, 3035.2, 3050.1, 3066.9, 3084.5, 3100, 3118.6, 3135.2, 3149.9, 3168.5, 3183.3, 3201.9, 3216.6, 3233.8, 3251.8, 3266.7, 3285.2, 3300, 3317.9,
        3335.2, 3350, 3368.5, 3384.6, 3400, 3418.5, 3435.2, 3451.8, 3467.5, 3485.1, 3500, 3518.6, 3533.3, 3551.5, 3567.7, 3585.2, 3600.4, 3617.8, 3635.2, 3650,
        3668.5, 3684.1, 3700.9, 3718.5, 3735.2, 3750, 3767.8, 3783.4, 3801.9, 3817.3, 3834.3, 3851.9, 3868.5, 3883.9, 3901.8, 3918.5, 3935.2, 3950.5, 3968.5, 3985.2,
        4000, 4018.6, 4035.2, 4051.9, 4066.7, 4083.5, 4100.2, 4116.6, 4133.3, 4151.6, 4166.7, 4184.1, 4200.3, 4218.5, 4235.2, 4249.9, 4268.6, 4283.3, 4301.8, 4318.5,
        4335.3, 4350, 4367, 4385.2, 4401.6, 4416.6, 4434.1, 4451.8, 4468.5, 4483.6, 4500, 4518.2, 4534.1, 4549.9, 4566.8, 4585.1, 4601.8, 4618.6, 4633.2, 4651.9,
        4666.7, 4685.2, 4700, 4718.6, 4734.1, 4751.2, 4768.5, 4785.2, 4801.5, 4816.6, 4835.2, 4851.7, 4867, 4883.3, 4901.8, 4916.6, 4935.2, 4949.9, 4968, 4983.4,
        5001.9
    ];

    static function main() {

        testRecordedTimesGetEvenSteps();
        testMissedFramesCountWholePeriods();
        testStaysOnTheRealTime();
        testPauseStartsAgain();
        testIrregularTimesGoThroughUntouched();
        testChangeOfDisplay();
        testNeverGoesBack();

        trace('FrameClockTest: ' + checks + ' checks, ' + failures + ' failed');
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

    /** Deterministic random in [0, 1) */
    static function rnd():Float {
        seed = (seed * 16807) % 2147483647;
        return seed / 2147483647;
    }

    /** Times of a display, with an error on each of them. */
    static function display(count:Int, period:Float, error:Float, start:Float = 5):Array<Float> {
        return [for (i in 0...count) start + i * period + (rnd() * 2 - 1) * error];
    }

    static function testRecordedTimesGetEvenSteps() {

        var clock = new FrameClock();
        var last = -1.0;
        var least = 1.0;
        var most = 0.0;
        var rawLeast = 1.0;
        var rawMost = 0.0;
        for (i in 0...RECORDED.length) {
            var even = clock.next(10 + RECORDED[i] / 1000);
            if (i > 40) {
                least = Math.min(least, even - last);
                most = Math.max(most, even - last);
                rawLeast = Math.min(rawLeast, (RECORDED[i] - RECORDED[i - 1]) / 1000);
                rawMost = Math.max(rawMost, (RECORDED[i] - RECORDED[i - 1]) / 1000);
            }
            last = even;
        }
        trace('recorded: steps of ' + rawLeast * 1000 + ' to ' + rawMost * 1000 + ' ms given, ' + least * 1000 + ' to ' + most * 1000 + ' ms out');
        check(rawMost - rawLeast > 0.003, 'the recorded times are uneven');
        check(most - least < 0.0005, 'even steps: ' + least + ' to ' + most);
        check(Math.abs(clock.period - 1 / 60) < 0.0002, 'period of the display: ' + clock.period);
        check(Math.abs(last - (10 + RECORDED[RECORDED.length - 1] / 1000)) < 0.003, 'on the real time at the end');

    }

    static function testMissedFramesCountWholePeriods() {

        var clock = new FrameClock();
        var times = display(200, 1 / 60, 0.002);
        var last = -1.0;
        for (i in 0...times.length) {
            // Frames 100 and 150 to 152 are missed
            if (i == 100 || (i >= 150 && i <= 152))
                continue;
            var even = clock.next(times[i]);
            var step = (even - last) * 60;
            if (i == 101)
                check(Math.abs(step - 2) < 0.03, 'two periods after a missed frame: ' + step);
            else if (i == 153)
                check(Math.abs(step - 4) < 0.03, 'four periods after three missed frames: ' + step);
            else if (i > 40)
                check(Math.abs(step - 1) < 0.03, 'one period at frame ' + i + ': ' + step);
            last = even;
        }
        check(clock.period > 0, 'still evened after missed frames');

    }

    static function testStaysOnTheRealTime() {

        // A display a little off 60 Hz, for ten minutes
        var clock = new FrameClock();
        var period = 1 / 59.94;
        var worst = 0.0;
        for (i in 0...36000) {
            var time = 3 + i * period + (rnd() * 2 - 1) * 0.002;
            var even = clock.next(time);
            worst = Math.max(worst, Math.abs(even - (3 + i * period)));
        }
        check(worst < 0.004, 'never far from the real time: ' + worst);

    }

    static function testPauseStartsAgain() {

        var clock = new FrameClock();
        var time = 0.0;
        for (i in 0...100)
            time = clock.next(1 + i / 60);
        check(clock.period > 0, 'evened before the pause');
        var even = clock.next(4);
        check(even == 4, 'the real time after a pause: ' + even);
        check(clock.period == 0, 'measured again after a pause');
        for (i in 1...40)
            even = clock.next(4 + i / 120);
        check(Math.abs(clock.period - 1 / 120) < 0.0001, 'the new period: ' + clock.period);

    }

    static function testIrregularTimesGoThroughUntouched() {

        // A display with a variable refresh rate: nothing to even
        var clock = new FrameClock();
        var time = 2.0;
        var changed = 0;
        for (i in 0...600) {
            time += 0.007 + rnd() * 0.02;
            if (clock.next(time) != time)
                changed++;
        }
        check(changed < 30, 'irregular times are given back as they are: ' + changed + ' changed');

    }

    static function testChangeOfDisplay() {

        // From 60 Hz to 120 Hz with no pause: the window moved to another display
        var clock = new FrameClock();
        var time = 1.0;
        var even = 0.0;
        for (i in 0...120) {
            time += 1 / 60;
            even = clock.next(time + (rnd() * 2 - 1) * 0.001);
        }
        check(Math.abs(clock.period - 1 / 60) < 0.0002, '60 Hz first: ' + clock.period);
        var last = even;
        var worst = 0.0;
        for (i in 0...200) {
            time += 1 / 120;
            even = clock.next(time + (rnd() * 2 - 1) * 0.0005);
            worst = Math.max(worst, Math.abs(even - time));
            if (i > 60)
                check(Math.abs((even - last) * 120 - 1) < 0.05, 'steps of the new display at frame ' + i + ': ' + (even - last) * 120);
            last = even;
        }
        check(Math.abs(clock.period - 1 / 120) < 0.0002, 'then 120 Hz: ' + clock.period);
        check(worst < 0.006, 'on the real time meanwhile: ' + worst);

    }

    static function testNeverGoesBack() {

        var clock = new FrameClock();
        var time = 1.0;
        var last = -1.0;
        var back = 0;
        for (i in 0...5000) {
            // Regular, then anything, then a pause, again and again
            var phase = Std.int(i / 250) % 4;
            time += switch phase {
                case 0: 1 / 60 + (rnd() * 2 - 1) * 0.004;
                case 1: rnd() * 0.05;
                case 2: 1 / 144 + (rnd() * 2 - 1) * 0.001;
                case _: i % 50 == 0 ? 2 : 1 / 30;
            }
            var even = clock.next(time);
            if (even <= last)
                back++;
            last = even;
        }
        check(back == 0, 'the time always goes forward: ' + back + ' times it did not');

    }

}

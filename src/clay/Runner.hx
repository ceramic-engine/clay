package clay;

// Original source: https://gist.github.com/underscorediscovery/e66e72ec702bdcedf5af45f8f4712109

#if (cpp || cs)
import sys.thread.Deque;
import sys.thread.Thread;
#end

/**
A simple Haxe class for easily running threads and calling functions on the primary thread.
from https://github.com/underscorediscovery/

Usage:
- call Runner.init() from your primary thread
- call Runner.tick() periodically to service callbacks (i.e inside your main loop)
- use Runner.thread(function() { ... }) to make a thread
- use Runner.runInMainThread(function() { ... }) to run code on the main thread
- use runInMainThreadBlocking to run code on the main thread and wait for the return value

*/
class Runner {

    #if (cpp || cs)

    static var mainThread:Thread;

    static var queue:Deque<Void->Void>;

    #end

    /**
     * Returns `true` if current running thread is main thread
     * @return Bool
     */
    public inline static function currentIsMainThread():Bool {

        #if (cpp || cs)
        return mainThread == null || mainThread == Thread.current();
        #else
        return true;
        #end

    }

    /**
     * Call this on your thread to make primary,
     * the calling thread will be used for callbacks.
     */
    @:noCompletion public static function init() {
        #if (cpp || cs)
        queue = new Deque<Void->Void>();
        mainThread = Thread.current();
        #end
    }

    /**
     * Call this on the primary manually,
     * Returns the number of callbacks called.
     */
    @:noCompletion public static function tick():Void {

        #if (cpp || cs)
        var more = true;
        var count = 0;

        while (more) {
            var item = queue.pop(false);
            if (item != null) {
                count++; item(); item = null;
            } else {
                more = false; break;
            }
        }
        #end

    }

    /**
     * Returns `true` if _running in background_ is emulated on this platform by
     * running _background_ code in main thread instead of using background thread.
     */
    inline public static function isEmulatingBackgroundWithMain():Bool {

        #if (cpp || cs)
        return false;
        #else
        return true;
        #end

    }

    /**
     * Call a function on the primary thread without waiting or blocking.
     * If you want return values see runInMainBlocking
     */
    public static function runInMain(_fn:Void->Void) {

        #if (cpp || cs)
        // At the end of the queue (`push` would add at the front): callbacks run in the order they were given
        queue.add(_fn);
        wakeMain();
        #else
        Immediate.push(_fn);
        if (Clay.app != null) Clay.app.throttle.markActive();
        #end

    }

    /**
     * Work was posted for the main thread: its loop wakes at once if it is waiting while
     * throttled (`config.idleUpdateRate`). Can be called from any thread.
     */
    public static function wakeMain():Void {

        #if (clay_sdl && cpp)
        clay.sdl.SDLRuntime.wake();
        #end

    }

    /**
     * Create a background thread using the given function, or just run (deferred) the function if threads are not supported
     */
    public static function runInBackground(fn:Void->Void):Void {

        #if (cpp || cs)
        Thread.create(fn);
        #else
        Immediate.push(fn);
        #end

    }

}
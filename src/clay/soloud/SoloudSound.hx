package clay.soloud;

import clay.audio.AudioHandle;
import clay.audio.AudioInstance;
import clay.audio.AudioSource;
import clay.audio.AudioState;

@:allow(clay.soloud.SoloudAudio)
class SoloudSound {

    var source:AudioSource = null;

    var soloudHandle:Int = -1;

    var audioInstance:AudioInstance = null;

    var handle:AudioHandle = -1;

    var state:AudioState = INVALID;

    var loop:Bool = false;

    var pan:Float = 0.0;

    var pitch:Float = 1.0;

    var volume:Float = 0.5;

    var timeResume:Float = -1;

    var timeResumeAppTime:Float = -1;

    var timePause:Float = -1;

    var busIndex:Int = -1;

    /** Played from samples in memory: it can loop on a region and tell where it is, to the sample */
    var region:Bool = false;

    /** Start of the loop, in seconds */
    var loopStart:Float = 0.0;

    /** End of the loop, in seconds. 0: the end of the sound */
    var loopEnd:Float = 0.0;

    /** How many times the sound went back to the start of its loop, as last read */
    var wraps:Int = 0;

    /** The sound reached its end: the END event that is emitted is not one of its loops */
    var over:Bool = false;

    private function new() {
        //
    }

/// Pool

    static var _pool:Array<SoloudSound> = [];

    public static function get():SoloudSound {

        if (_pool.length > 0)
            return _pool.pop();
        else {
            var instance = new SoloudSound();
            return instance;
        }

    }

    public function recycle() {

        source = null;
        soloudHandle = -1;
        audioInstance = null;
        handle = -1;
        state = INVALID;
        loop = false;
        pan = 0.0;
        pitch = 1.0;
        volume = 0.5;
        timeResume = -1;
        timeResumeAppTime = -1;
        timePause = -1;
        busIndex = -1;
        region = false;
        loopStart = 0.0;
        loopEnd = 0.0;
        wraps = 0;
        over = false;
        _pool.push(this);

    }

}

package clay.soloud;

import clay.Types;
import clay.audio.AudioData;
import clay.audio.AudioData;
import clay.audio.AudioFormat;
import clay.audio.AudioFormat;
import clay.audio.AudioHandle;
import clay.audio.AudioInstance;
import clay.audio.AudioSource;
import clay.audio.AudioState;
import clay.buffers.Float32Array;
import clay.buffers.Uint8Array;
import haxe.io.Path;
import soloud.RegionWav;
import soloud.Soloud;
import soloud.Wav;
import soloud.WavStream;
import sys.FileSystem;
import sys.io.File;

using StringTools;

#if clay_sdl
import clay.sdl.SDL;
#end

#if soloud_custom_backend
@:headerCode('#include "soloud_custom_backend.h"')
#elseif clay_sdl
@:headerCode('#include <SDL3/SDL.h>')
#end
@:allow(clay.audio.AudioInstance)
@:allow(clay.audio.AudioSource)
class SoloudAudio extends clay.base.BaseAudio {

    // This is mostly used to have similar volumes
    // between web and native implementations
    public static var VOLUME_FACTOR:Float = 1.75;

    @:unreflective var soloud:Soloud;

    var suspended:Bool = false;

    /**
     * `true` once the audio engine is initialized (it stays `true` while
     * audio is suspended, unlike `active`)
     */
    var inited:Bool = false;

    var handleSeq:Int = 0;

    public var active(default, null):Bool = false;

    var instances:IntMap<SoloudSound> = new IntMap();

    var handles:Array<Int> = [];

    var suspendedHandles:Array<Int> = [];

    var bussesByIndex:Array<SoloudBus> = [];

    /**
     * The bus every other bus plays into: a filter or a volume set on it
     * applies to everything that is heard.
     */
    public static inline var MASTER_BUS:Int = 0;

    var endedHandles:Array<Int> = [];

    /**
     * Seconds without any sound playing before the audio device is stopped
     * (default `-1`: never). Stopped, the device no longer calls the mixer
     * and its thread waits without waking up, so an app at rest spends no
     * processor time on audio. It starts again as soon as a sound plays,
     * with the latency of the system to open its stream (a few milliseconds
     * to tens of milliseconds): leave it at `-1` for a game whose sounds
     * must start at once. While the device is stopped the clock of the
     * engine (`time()`) stands still and bus levels read 0. Paused sounds
     * do not keep the device running. With `suspend()`, the device is
     * stopped at once. The tail of a bus filter (a reverb) still sounding
     * after the last sound ended is cut if it lasts longer than the delay.
     * Backends that cannot stop their device (SDL, a custom backend) ignore
     * it.
     */
    public var idleStopDelay:Float = -1;

    /** Whether the device was stopped (see `idleStopDelay`). */
    public var deviceStopped(default, null):Bool = false;

    /** When the last sound stopped playing (`Runtime.timestamp()`), -1 while one plays. */
    var idleSince:Float = -1;

    override public function new(app:Clay) {

        super(app);

    }

    override function init() {

        super.init();

        if (!app.config.audio) {
            // No SoLoud instance, no audio device and no audio thread
            enabled = false;
            Log.debug('Audio / disabled by config');
            return;
        }

        soloud = Soloud.create();
        var result = SoloudAudioBackend.init(soloud);
        if (result == 0) {
            active = true;
            inited = true;
            // A muted backend (CLAY_AUDIO_MUTED, see SoloudAudioBackend) is
            // printed in every build, so that a run meant to be silent can
            // be checked from its output.
            final backendName:String = soloud.getBackendString();
            if (backendName.indexOf('muted') != -1)
                Log.info('Audio / backend: ' + backendName);
            else
                Log.debug('Audio / backend: ' + backendName);
        }
        else {
            var error:SoloudErrors = result;
            Log.error('Failed to init audio: ' + error);
        }

    }

    override function shutdown() {

        if (!enabled) {
            super.shutdown();
            return;
        }

        // The busses first: stopping or destroying a bus calls the SoLoud
        // instance it plays on, which must still exist (destroyed first, the
        // app crashed here when it quit after a sound was played, and the
        // system took seconds to end the process)
        // The master bus last: the other busses play on it
        var i = bussesByIndex.length - 1;
        while (i >= 0) {
            final soloudBus = bussesByIndex[i];
            if (soloudBus != null) {
                bussesByIndex[i] = null;
                soloudBus.bus.stop();
                soloudBus.destroy();
            }
            i--;
        }

        soloud.deinit();
        soloud.destroy();
        soloud = untyped __cpp__('NULL');

        super.shutdown();

    }

    override function tick(delta:Float) {

        for (i in 0...handles.length) {
            #if cpp
            var handle = cpp.NativeArray.unsafeGet(handles, i);
            #else
            var handle = handles[i];
            #end
            var sound = soundOf(handle);
            if (sound.region && sound.state == PLAYING && !soloud.isValidVoiceHandle(sound.soloudHandle)) {
                // The engine dropped the voice: the sound reached its end,
                // or its end position, which a sound that loops can have too
                endedHandles.push(handle);
            }
            else if (sound.loop && sound.region) {
                if (sound.state == PLAYING) {
                    // The voice counts each time it goes back to the start of its loop
                    final wraps = Soloud.regionWraps(soloud, sound.soloudHandle);
                    if (wraps > sound.wraps) {
                        sound.wraps = wraps;
                        emitAudioEvent(END, handle);
                    }
                }
            }
            else if (sound.loop) {
                switch sound.state {
                    default:
                    case PLAYING:
                        var time = switch sound.state {
                            case PLAYING: sound.timeResume + (app.timestamp - sound.timeResumeAppTime) * sound.pitch;
                            default: 0.0;
                        }
                        var duration = sound.source.getDuration();
                        if (duration > 0) {
                            if (time >= duration) {
                                emitAudioEvent(END, handle);
                                while (time >= duration) {
                                    time -= duration;
                                    sound.timeResumeAppTime += duration / sound.pitch;
                                }
                            }
                        }
                }
            }
            else if (sound.state == PLAYING && !soloud.isValidVoiceHandle(sound.soloudHandle)) {
                // The engine dropped the voice: the sound reached its end
                endedHandles.push(handle);
            }
        }

        // Ended sounds are handled once the loop above is done: it changes `handles`
        while (endedHandles.length > 0) {
            var handle = endedHandles[endedHandles.length - 1];
            endedHandles.resize(endedHandles.length - 1);
            var sound = soundOf(handle);
            if (sound != null) {
                sound.over = true;
                emitAudioEvent(END, handle);
                // A listener of the event may have stopped it already
                if (soundOf(handle) == sound) {
                    destroySound(sound);
                }
            }
        }

        if (inited) {
            if (idleStopDelay < 0) {
                if (deviceStopped) startDevice();
            }
            else if (!deviceStopped) {
                if (anyPlaying()) {
                    idleSince = -1;
                }
                else {
                    final now = Runtime.timestamp();
                    if (idleSince < 0) idleSince = now;
                    else if (now - idleSince >= idleStopDelay) stopDevice();
                }
            }
        }

    }

    /** Whether a sound plays (paused ones do not count). */
    function anyPlaying():Bool {

        for (i in 0...handles.length) {
            #if cpp
            var handle = cpp.NativeArray.unsafeGet(handles, i);
            #else
            var handle = handles[i];
            #end
            if (soundOf(handle).state == PLAYING) return true;
        }
        return false;

    }

    /**
     * Stops the audio device (see `idleStopDelay`). Never called while the
     * mixer is held by a batch: stopping waits for the mixer to finish.
     */
    function stopDevice():Void {

        #if !soloud_custom_backend
        if (SoloudAudioBackend.setDeviceStarted(false)) {
            deviceStopped = true;
            Log.debug('Audio / device stopped');
        }
        #end

    }

    /** Starts the audio device again, before a sound plays. */
    inline function wake():Void {

        if (deviceStopped) startDevice();

    }

    function startDevice():Void {

        deviceStopped = false;
        idleSince = -1;
        #if !soloud_custom_backend
        if (!SoloudAudioBackend.setDeviceStarted(true))
            Log.error('Audio / failed to start the device again');
        else
            Log.debug('Audio / device started');
        #end

    }

    function handleSourceDestroyed(source:AudioSource):Void {

        //

    }

    function handleInstanceDestroyed(handle:AudioHandle):Void {

        stop(handle);

    }

    public function instanceOf(handle:AudioHandle):AudioInstance {

        var sound = soundOf(handle);
        if (sound == null) return null;

        return sound.audioInstance;

    }

    inline function soundOf(handle:AudioHandle):SoloudSound {

        return instances.get(handle);

    }

    public function play(source:AudioSource, volume:Float, paused:Bool, bus:Int):AudioHandle {

        return _play(source, volume, paused, false, bus);

    }

    public function loop(source:AudioSource, volume:Float, paused:Bool, bus:Int):AudioHandle {

        return _play(source, volume, paused, true, bus);

    }

    /**
     * When `attachHaxeThread` is `false`, the audio thread is NOT attached
     * to the haxe runtime around the callback calls: only pass raw native
     * function pointers in that case, never haxe functions.
     */
    public function createBusFilter(
        busIndex:Int,
        createFunc:cpp.Callable<(busIndex:Int, instanceId:Int)->Void>,
        destroyFunc:cpp.Callable<(busIndex:Int, instanceId:Int)->Void>,
        filterFunc:cpp.Callable<(busIndex:Int, instanceId:Int, aBuffer:cpp.RawPointer<cpp.Float32>, aSamples:cpp.UInt32, aChannels:cpp.UInt32, aSamplerate:cpp.Float32, time:cpp.Float64)->Void>,
        attachHaxeThread:Bool = true
    ):Void {

        if (!enabled) return;

        var bus = resolveBus(busIndex).bus;
        var filter = Soloud.createFilterFunction(
            busIndex,
            createFunc,
            destroyFunc,
            filterFunc,
            attachHaxeThread
        );
        bus.setFilter(0, filter);

    }

    /**
     * Takes the filter set with `createBusFilter()` off the given bus.
     *
     * The engine destroys the filter instance of the bus while holding its
     * audio mutex: once this returns, the audio thread is not inside the
     * filter function of that bus and does not call it anymore. `destroyFunc`
     * is called on the calling thread, before this returns.
     *
     * Only call it for a bus that got a filter with `createBusFilter()`.
     */
    public function destroyBusFilter(busIndex:Int):Void {

        if (!enabled) return;
        if (busIndex < 0 || busIndex >= bussesByIndex.length) return;

        final soloudBus = bussesByIndex[busIndex];
        if (soloudBus == null) return;

        var bus = soloudBus.bus;
        bus.setFilter(0, untyped __cpp__('NULL'));

        // Nothing refers to the filter anymore: the bus forgot it and its instance is gone
        Soloud.destroyFilterFunction(busIndex);

    }

    /**
     * Until `endBatch()`, the engine mixes nothing: what is asked in between
     * (sounds started, paused, resumed, their volume, pitch or pan changed)
     * is heard from the same block on. Sounds started in a batch start on
     * the same sample. Keep a batch short: the audio thread waits for it.
     */
    public function beginBatch():Void {

        if (!enabled || !inited) return;
        Soloud.batchBegin(soloud);

    }

    public function endBatch():Void {

        if (!enabled || !inited) return;
        Soloud.batchEnd(soloud);

    }

    /**
     * The time of the audio engine, in seconds: the clock `playScheduled()`
     * refers to. It moves forward by one block at a time.
     */
    public function time():Float {

        if (!enabled || !inited) return 0.0;
        return Soloud.engineTime(soloud);

    }

    /**
     * Plays a sound that starts at the given time of the audio engine (see
     * `time()`), to the sample, with its pan, pitch, position and looping
     * set before its first sample is heard. A time that is past starts the
     * sound as soon as possible. A streamed sound starts right away.
     */
    public function playScheduled(source:AudioSource, volume:Float, pan:Float, pitch:Float, position:Float, loop:Bool, busIndex:Int, time:Float):AudioHandle {

        if (!enabled) return -1;

        wake();
        Soloud.batchBegin(soloud);

        final handle = _play(source, volume, false, loop, busIndex, true);
        final sound = soundOf(handle);
        if (sound != null) {
            if (pan != 0) this.pan(handle, pan);
            if (pitch != 1) this.pitch(handle, pitch);
            if (position != 0) this.position(handle, position);
            if (sound.region) {
                Soloud.startVoiceAt(soloud, sound.soloudHandle, time);
            }
            else {
                soloud.setPause(sound.soloudHandle, false);
            }
        }

        Soloud.batchEnd(soloud);

        return handle;

    }

    /**
     * Sets the part of a sound it loops on, in seconds. `end` <= 0 is the
     * end of the sound. Only for sounds played from memory.
     */
    public function setLoopRegion(handle:AudioHandle, start:Float, end:Float):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        sound.loopStart = start > 0 ? start : 0.0;
        sound.loopEnd = end > 0 ? end : 0.0;

        if (sound.region) {
            Soloud.regionSetLoop(soloud, sound.soloudHandle, sound.loop, sound.loopStart, sound.loopEnd);
        }

    }

    /**
     * Makes a sound end when it reaches a position, in seconds. `end` <= 0
     * is the end of the sound. Only for sounds played from memory.
     */
    public function setEndPosition(handle:AudioHandle, end:Float):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        if (sound.region) {
            Soloud.regionSetEnd(soloud, sound.soloudHandle, end);
        }

    }

    /**
     * Brings the volume of a sound to a value over a duration, by the engine
     */
    public function fadeVolume(handle:AudioHandle, volume:Float, duration:Float):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        sound.volume = volume;
        soloud.fadeVolume(sound.soloudHandle, volume * VOLUME_FACTOR, duration);

    }

    /**
     * Brings the volume of a bus to a value over a duration, by the engine
     */
    public function fadeBusVolume(busIndex:Int, volume:Float, duration:Float):Void {

        if (!enabled || !inited) return;
        if (busIndex < 0) return;

        final soloudBus = resolveBus(busIndex);
        soloudBus.volume = volume;
        soloud.fadeVolume(soloudBus.soloudHandle, volume, duration);

    }

    /**
     * `held`: the voice is created paused and left so, without being told
     * paused: who asked starts it (see `playScheduled()`).
     */
    function _play(source:AudioSource, volume:Float, paused:Bool, loop:Bool, busIndex:Int, held:Bool = false):AudioHandle {

        // Audio disabled by config: nothing to play on
        if (!enabled) return -1;

        var data:SoloudAudioData = cast source.data;
        var handle = handleSeq;

        var inst = source.instance(handle);
        var soloudHandle:Int = -1;

        if (!paused || held) wake();

        var bus = resolveBus(busIndex).bus;

        if (data.isStream) {
            soloudHandle = bus.play(data.wavStream, volume * VOLUME_FACTOR, 0.0, paused || held);
            if (loop)
                soloud.setLooping(soloudHandle, true);
        } else {
            if (data.regionWav == null) {
                data.regionWav = RegionWav.create(data.wav);
            }
            // The voice and its looping reach the engine together
            Soloud.batchBegin(soloud);
            soloudHandle = bus.play(data.regionWav, volume * VOLUME_FACTOR, 0.0, paused || held);
            if (loop)
                Soloud.regionSetLoop(soloud, soloudHandle, true, 0.0, 0.0);
            Soloud.batchEnd(soloud);
        }

        var sound = SoloudSound.get();
        sound.source = source;
        sound.soloudHandle = soloudHandle;
        sound.audioInstance = inst;
        sound.handle = handle;
        sound.state = PLAYING;
        sound.loop = loop;
        sound.volume = volume;
        sound.timeResume = 0.0;
        sound.timeResumeAppTime = Runtime.timestamp();
        sound.timePause = -1;
        sound.busIndex = busIndex;
        sound.region = !data.isStream;
        instances.set(handle, sound);
        handles.push(handle);

        handleSeq++;

        if (paused && !held)
            pause(handle);

        return handle;

    }

    // Returns the wrapper rather than the raw native pointer: methods with
    // raw pointer signatures cannot get valid scriptable glue (-D scriptable)
    function resolveBus(busIndex:Int):SoloudBus {

        while (busIndex >= bussesByIndex.length) {
            bussesByIndex.push(null);
        }

        var soloudBus = bussesByIndex[busIndex];
        if (soloudBus == null) {
            soloudBus = new SoloudBus();
            bussesByIndex[busIndex] = soloudBus;
            final _bus = soloudBus.bus;
            if (busIndex == MASTER_BUS) {
                soloudBus.soloudHandle = soloud.play(untyped _bus);
            }
            else {
                // Every other bus plays on the master bus, at full level
                // on both channels: the engine pans what it plays with a
                // constant power law, which takes 3 dB off a centered voice.
                // That is right once (the master bus on the engine, as
                // busses always played), not once more for a bus inside it.
                final _master = resolveBus(MASTER_BUS).bus;
                soloudBus.soloudHandle = _master.play(untyped _bus);
                soloud.setPanAbsolute(soloudBus.soloudHandle, 1.0, 1.0);
            }
            // A bus only finds its own handle when a sound is played on it.
            // Until then the engine takes it for 0, the bus handle of what
            // plays straight on the engine: destroying a bus that never
            // played anything would stop the master bus and every bus with it.
            _bus.findBusHandle();
        }
        return soloudBus;

    }

    /**
     * Sets the volume of a bus, applied after the filters of that bus. The
     * volume of the master bus (`MASTER_BUS`) applies to every sound.
     */
    public function setBusVolume(busIndex:Int, volume:Float):Void {

        if (!enabled || !inited) return;
        if (busIndex < 0) return;

        final soloudBus = resolveBus(busIndex);
        soloudBus.volume = volume;
        soloud.setVolume(soloudBus.soloudHandle, volume);

    }

    var masterMetered:Bool = false;

    /**
     * The level of a bus: the highest sample of the last block the engine
     * mixed. For the master bus it is what leaves the engine, after its
     * filters and its volume. For another bus it is what its sounds give
     * together, before its filters, times its volume, at the scale of the
     * output (see `busLevelScale()`): a bus with filters is better read
     * where its filters end.
     *
     * The engine only keeps levels once they were asked for.
     */
    public function busLevel(busIndex:Int):Float {

        if (!enabled || !inited) return 0.0;
        if (busIndex < 0) return 0.0;
        // Stopped, the device mixes nothing (the meters keep their last values)
        if (deviceStopped) return 0.0;

        if (busIndex == MASTER_BUS) {
            if (!masterMetered) {
                masterMetered = true;
                soloud.setVisualizationEnable(true);
                return 0.0;
            }
            final left:Float = soloud.getApproximateVolume(0);
            final right:Float = soloud.getApproximateVolume(1);
            return left > right ? left : right;
        }

        if (busIndex >= bussesByIndex.length) return 0.0;
        final soloudBus = bussesByIndex[busIndex];
        if (soloudBus == null) return 0.0;

        if (!soloudBus.metered) {
            soloudBus.metered = true;
            soloudBus.bus.setVisualizationEnable(true);
            return 0.0;
        }
        final left:Float = soloudBus.bus.getApproximateVolume(0);
        final right:Float = soloudBus.bus.getApproximateVolume(1);
        return (left > right ? left : right) * soloudBus.volume * busLevelScale();

    }

    /**
     * What the engine does to the sound of a bus between that bus and the
     * output, with the master bus at full volume: the master bus is
     * centered, which takes 3 dB off with the pan law of the engine, and the
     * engine scales its output after clipping. Levels of busses are given
     * with it, so that they compare with the level of the master bus.
     */
    public function busLevelScale():Float {

        if (!enabled || !inited) return 1.0;
        return 0.7071067811865476 * soloud.getPostClipScaler();

    }

    public function getBusVolume(busIndex:Int):Float {

        if (busIndex < 0 || busIndex >= bussesByIndex.length) return 1.0;

        final soloudBus = bussesByIndex[busIndex];
        return soloudBus != null ? soloudBus.volume : 1.0;

    }

    /**
     * Destroys a bus: the sounds playing on it are stopped. The master bus
     * cannot be destroyed. A filter set with `createBusFilter()` must have
     * been taken off the bus before, with `destroyBusFilter()`.
     */
    public function destroyBus(busIndex:Int):Void {

        if (!enabled || !inited) return;
        if (busIndex <= MASTER_BUS || busIndex >= bussesByIndex.length) return;

        final soloudBus = bussesByIndex[busIndex];
        if (soloudBus == null) return;

        // Stop the sounds of this bus (from the end: stopping removes from `handles`)
        var i = handles.length - 1;
        while (i >= 0) {
            if (i < handles.length) {
                final sound = soundOf(handles[i]);
                if (sound != null && sound.busIndex == busIndex) {
                    stop(sound.handle);
                }
            }
            i--;
        }

        bussesByIndex[busIndex] = null;
        soloud.stop(soloudBus.soloudHandle);
        soloudBus.bus.stop();
        soloudBus.destroy();

    }

    public function stop(handle:AudioHandle):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        if (sound.state != STOPPED)
            Log.debug('Audio / stop handle=$handle' + (sound.source != null && sound.source.data != null ? ', '+sound.source.data.id : ''));

        soloud.stop(sound.soloudHandle);

        destroySound(sound);

        sound.state = STOPPED;

    }

    function destroySound(sound:SoloudSound) {

        // No END event here: it is only emitted when a sound reaches its end
        // by itself (see `tick()`), not when it is stopped

        if (instances.exists(sound.handle)) {
            instances.remove(sound.handle);
            handles.remove(sound.handle);
            suspendedHandles.remove(sound.handle);
            emitAudioEvent(DESTROYED, sound.handle);
        }

        sound.recycle();
        sound = null;

    }

    public function suspend():Void {

        if (!active)
            return;
        if (suspended)
            return;

        suspended = true;
        active = false;

        for (i in 0...handles.length) {
            #if cpp
            var handle = cpp.NativeArray.unsafeGet(handles, i);
            #else
            var handle = handles[i];
            #end
            var sound = soundOf(handle);
            switch sound.state {
                default:
                case PLAYING:
                    pause(handle);
                    suspendedHandles.push(handle);
            }
        }

        // Nothing plays until `resume()`: the device can stop now
        if (idleStopDelay >= 0 && inited && !deviceStopped) stopDevice();

    }

    public function resume():Void {

        if (active)
            return;
        if (!suspended)
            return;

        suspended = false;
        active = true;

        while (suspendedHandles.length > 0) {
            // Last value without `pop()`, which boxes the Int it returns (`Null<Int>`) on hxcpp
            var handle = suspendedHandles[suspendedHandles.length - 1];
            suspendedHandles.resize(suspendedHandles.length - 1);
            unPause(handle);
        }

    }

    public function pan(handle:AudioHandle, pan:Float):Void {

        var sound = soundOf(handle);
        if (sound == null)
            return;

        Log.debug('Audio / pan=$pan handle=$handle, ' + sound.source.data.id);

        sound.pan = pan;
        soloud.setPan(sound.soloudHandle, pan);

    }

    public function volume(handle:AudioHandle, volume:Float):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        Log.debug('Audio / volume=$volume handle=$handle, ' + sound.source.data.id);

        sound.volume = volume;
        soloud.setVolume(sound.soloudHandle, volume * VOLUME_FACTOR);

    }

    public function pitch(handle:AudioHandle, pitch:Float):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        Log.debug('Audio / pitch=$pitch handle=$handle, ' + sound.source.data.id);

        sound.pitch = pitch;

        var position = positionOf(handle);
        if (sound.state == PLAYING) {
            // Adjust timeResumeAppTime so that it matches the new pitch
            sound.timeResumeAppTime = sound.timeResume + Runtime.timestamp() - (position / sound.pitch);
        }

        soloud.setRelativePlaySpeed(sound.soloudHandle, pitch);

    }

    public function position(handle:AudioHandle, time:Float):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        Log.debug('Audio / position=$time handle=$handle, ' + sound.source.data.id);

        if (sound.region) {
            // A sound played from memory moves at once and stays the same voice
            if (sound.state == PAUSED) sound.timePause = time;
            sound.timeResume = time;
            sound.timeResumeAppTime = Runtime.timestamp();
            soloud.seek(sound.soloudHandle, time);
        }
        else if (sound.state == PAUSED) {
            sound.timePause = time;
        }
        else {
            sound.timeResume = time;
            sound.timeResumeAppTime = Runtime.timestamp();

            // Stopping the sound to start a new one at the right position
            // was the only way I found to get consistent behaviour.

            soloud.stop(sound.soloudHandle);

            // On the bus the sound was playing on
            var bus = resolveBus(sound.busIndex).bus;
            var data:SoloudAudioData = cast sound.source.data;
            if (data.isStream) {
                sound.soloudHandle = bus.play(data.wavStream, sound.volume * VOLUME_FACTOR, sound.pan, false);
            } else {
                sound.soloudHandle = bus.play(data.wav, sound.volume * VOLUME_FACTOR, sound.pan, false);
            }
            soloud.setLooping(sound.soloudHandle, sound.loop);
            soloud.seek(sound.soloudHandle, time);
            soloud.setRelativePlaySpeed(sound.soloudHandle, sound.pitch);
        }

    }

    public function pause(handle:AudioHandle):Void {

        var sound = soundOf(handle);
        if (sound == null)
            return;
        if (sound.state != PLAYING) {
            // Paused by `suspend()`, and now asked to pause: it stays
            // paused when audio resumes
            if (suspended) suspendedHandles.remove(handle);
            return;
        }

        Log.debug('Audio / pause handle=$handle, ' + sound.source.data.id);

        var timePause = positionOf(handle);
        sound.timePause = timePause;
        sound.state = PAUSED;

        soloud.setPause(sound.soloudHandle, true);

    }

    public function unPause(handle:AudioHandle):Void {

        var sound = soundOf(handle);
        if (sound == null)
            return;
        if (sound.state != PAUSED)
            return;

        if (suspended) {
            // Nothing plays while audio is suspended: it resumes with the rest
            if (suspendedHandles.indexOf(handle) == -1) suspendedHandles.push(handle);
            return;
        }

        Log.debug('Audio / unpause handle=$handle, ' + sound.source.data.id);

        wake();

        sound.timeResume = sound.timePause >= 0 ? sound.timePause : 0;
        sound.timeResumeAppTime = Runtime.timestamp();
        sound.timePause = -1;

        soloud.setPause(sound.soloudHandle, false);

        sound.state = PLAYING;

    }

    public function positionOf(handle:AudioHandle):Float {

        var sound = soundOf(handle);
        if (sound == null) return 0.0;

        if (sound.region && (sound.state == PLAYING || sound.state == PAUSED)) {
            // Where the voice really is, loops included
            final position:Float = Soloud.regionPosition(soloud, sound.soloudHandle);
            if (position >= 0) {
                final duration = sound.source.getDuration();
                return duration > 0 && position > duration ? duration : position;
            }
        }

        switch sound.state {
            case INVALID | STOPPED:
                return 0.0;
            case PLAYING | PAUSED:
                var time = switch sound.state {
                    case PAUSED: sound.timePause;
                    case PLAYING: sound.timeResume + (Runtime.timestamp() - sound.timeResumeAppTime) * sound.pitch;
                    default: 0.0;
                }
                var duration = sound.source.getDuration();
                if (duration > 0) {
                    if (sound.loop) {
                        time = time % duration;
                    }
                    else if (time > duration) {
                        time = duration;
                    }
                }
                return time;
        }

        return 0.0;

    }

    public function panOf(handle:AudioHandle):Float {

        var sound = soundOf(handle);
        if (sound == null) return 0.0;

        return sound.pan;

    }

    public function pitchOf(handle:AudioHandle):Float {

        var sound = soundOf(handle);
        if (sound == null) return 1.0;

        return sound.pitch;

    }

    public function volumeOf(handle:AudioHandle):Float {

        var sound = soundOf(handle);
        if (sound == null) return 0.0;

        return sound.volume;

    }

    public function stateOf(handle:AudioHandle):AudioState {

        var sound = soundOf(handle);
        if (sound == null) return INVALID;

        return sound.state;

    }

    /**
     * Whether a sound reached its end. `true` while the END event of its
     * end is emitted: the END event is also emitted each time a sound that
     * loops starts over, and this is what tells the two apart.
     */
    public function isOver(handle:AudioHandle):Bool {

        var sound = soundOf(handle);
        if (sound == null) return false;

        return sound.over;

    }

    public function loopOf(handle:AudioHandle):Bool {

        var sound = soundOf(handle);
        if (sound == null) return false;

        return sound.loop;

    }

    /**
     * Changes whether a sound that is playing or paused loops
     */
    public function setLoop(handle:AudioHandle, loop:Bool):Void {

        var sound = soundOf(handle);
        if (sound == null) return;
        if (sound.loop == loop) return;

        if (sound.region) {
            sound.loop = loop;
            Soloud.regionSetLoop(soloud, sound.soloudHandle, loop, sound.loopStart, sound.loopEnd);
            return;
        }

        // The position before the change: a looping sound wraps it
        var position = positionOf(handle);

        sound.loop = loop;
        soloud.setLooping(sound.soloudHandle, loop);

        switch sound.state {
            case PAUSED:
                sound.timePause = position;
            case PLAYING:
                sound.timeResume = position;
                sound.timeResumeAppTime = Runtime.timestamp();
            default:
        }

    }

    override function isSynchronous():Bool {

        return true;

    }

    override function loadData(path:String, isStream:Bool, format:AudioFormat, async:Bool = false, ?callback:(data:AudioData)->Void):AudioData {

        if (path == null)
            throw 'path is null!';

        if (format == null)
            format = AudioFormat.fromPath(path);

        if (async) {
            Clay.app.backgroundQueue.schedule(function() {
                var data = loadData(path, isStream, format, false);
                Runner.runInMain(function() {
                    if (callback != null) {
                        Immediate.push(() -> {
                            callback(data);
                        });
                    }
                });
            });
            return null;
        }

        var data:AudioData = switch format {
            case WAV | OGG | MP3 | FLAC: audioDataFromFile(app, path, isStream, format);
            case _: null;
        }

        if (callback != null) {
            Immediate.push(() -> {
                callback(data);
            });
        }
        return data;

    }

    /** Returns an AudioData instance from the given bytes */
    public static function dataFromBytes(app:Clay, id:String, bytes:Uint8Array, ?format:AudioFormat):AudioData {

        if (id == null)
            throw 'id is null!';
        if (bytes == null)
            throw 'bytes is null!';

        if (format == null) format = AudioFormat.fromPath(id);

        var info = switch format {
            case WAV | OGG | MP3 | FLAC: audioDataFromBytes(app, id, bytes, format);
            case _: null;
        }

        return info;

    }

    /**
     * Creates AudioData from raw PCM Float32 samples.
     *
     * @param id Unique identifier for this audio data
     * @param pcmData Float32Array containing the raw PCM samples
     * @param sampleFrames Number of sample frames (samples per channel)
     * @param channels Number of audio channels (1 = mono, 2 = stereo, etc.)
     * @param sampleRate Sample rate in Hz (e.g., 44100)
     * @param interleaved Whether the PCM data is interleaved (LRLRLR...) or planar (LLL...RRR...)
     * @param format Optional audio format information
     * @param callback Optional callback when AudioData is ready
     */
    public function dataFromPCM(
        id:String,
        pcmData:Float32Array,
        sampleFrames:Int,
        channels:Int,
        sampleRate:Float,
        interleaved:Bool = true,
        ?format:AudioFormat,
        ?callback:(data:AudioData)->Void
    ):AudioData {
        if (!active) {
            if (callback != null) {
                Immediate.push(() -> {
                    callback(null);
                });
            }
            return null;
        }

        if (id == null) throw 'id is null!';
        if (pcmData == null) throw 'pcmData is null!';
        if (sampleFrames <= 0) throw 'sampleFrames must be positive!';
        if (sampleRate <= 0) throw 'sampleRate must be positive!';
        if (channels <= 0) throw 'channels must be positive!';

        try {
            var wav = Wav.create();

            // Soloud expects interleaved data, so convert if needed
            var soloudData:Float32Array;
            if (interleaved) {
                soloudData = pcmData;
            } else {
                // Convert planar to interleaved format
                soloudData = new Float32Array(sampleFrames * channels);
                var samplesPerChannel = Std.int(pcmData.length / channels);
                for (frame in 0...sampleFrames) {
                    for (channel in 0...channels) {
                        var planarIndex = channel * samplesPerChannel + frame;
                        var interleavedIndex = frame * channels + channel;
                        if (planarIndex < pcmData.length) {
                            soloudData[interleavedIndex] = pcmData[planarIndex];
                        } else {
                            soloudData[interleavedIndex] = 0.0; // Fill with silence if not enough data
                        }
                    }
                }
            }

            // Load the raw wave data into Soloud
            // aLength parameter is total number of samples (frames * channels)
            var result = wav.loadRawWave(
                untyped __cpp__('(float*)&{0}[0]', soloudData.buffer),
                sampleFrames * channels, // Total samples
                sampleRate,
                channels,
                true, // Copy the data so we don't have to worry about ownership
                false // Don't take ownership since we're copying
            );

            if (result != 0) {
                var error:SoloudErrors = result;
                Log.error('Audio / Failed to load PCM data into Soloud for `$id`: $error');
                wav.destroy();
                if (callback != null) {
                    Immediate.push(() -> {
                        callback(null);
                    });
                }
                return null;
            }

            var data = new SoloudAudioData(app, {
                id: id,
                isStream: false,
                format: format,
                length: wav.mSampleCount,
                channels: channels,
                duration: wav.getLength(),
                rate: Std.int(sampleRate)
            });
            data.wav = wav;

            Log.debug('Audio / Created AudioData from PCM: $id ($channels channels, $sampleFrames frames, ${sampleRate}Hz, ${interleaved ? "interleaved" : "planar"})');

            if (callback != null) {
                Immediate.push(() -> {
                    callback(data);
                });
            }

            return data;

        } catch (error:Dynamic) {
            Log.error('Audio / Failed to create audio data from PCM for `$id`: $error');
            if (callback != null) {
                Immediate.push(() -> {
                    callback(null);
                });
            }
        }

        return null;
    }

    #if android
    /**
     * Whether `path` is a file of the app's assets, which soloud can't read by itself on
     * android: `assets/...`, or with SDL3 a scheme-style path (`assets://assets/...`).
     */
    static function isAndroidAssetPath(path:String):Bool {

        return path.startsWith('assets/') || path.indexOf('://') != -1;

    }

    /**
     * `path` without its scheme, if any, to name the extracted copy of the asset.
     */
    static function androidAssetRelativePath(path:String):String {

        final schemeIndex = path.indexOf('://');
        return schemeIndex != -1 ? path.substring(schemeIndex + 3) : path;

    }
    #end

    /**
     * Decodes a whole sound file. It can take more than 100 ms for a music, on any
     * thread: the garbage collector must not wait for it.
     */
    @:unreflective static function loadFile(wav:Wav, path:String):Int {

        var result:Int = 0;
        untyped __cpp__('const char *file = {0}.utf8_str(); { ::hx::AutoGCFreeZone zone; {1} = {2}->load(file); }', path, result, wav);
        return result;

    }

    /** The same for a streamed sound, whose file is opened and measured. */
    @:unreflective static function loadStreamFile(wavStream:WavStream, path:String):Int {

        var result:Int = 0;
        untyped __cpp__('const char *file = {0}.utf8_str(); { ::hx::AutoGCFreeZone zone; {1} = {2}->load(file); }', path, result, wavStream);
        return result;

    }

    static function audioDataFromFile(app:Clay, path:String, isStream:Bool, format:AudioFormat):AudioData {

        var wav:Wav = untyped __cpp__('NULL');
        var wavStream:WavStream = untyped __cpp__('NULL');

        if (format == null)
            format = AudioFormat.fromPath(path);

        var length:Int = 0;
        var duration:Float = 0;
        var numChannels:Int = 1;
        var sampleRate:Float = 0;

        if (isStream) {
            wavStream = WavStream.create();

            #if android
            var result;
            if (isAndroidAssetPath(path)) {
                // On android, soloud is not capable of directly reading the assets folder files,
                // so we first extract the asset file to a place exploitable by soloud and use that.
                var extractedPath = Path.join([app.io.appPathPrefs(), 'clay', 'extracted', androidAssetRelativePath(path)]);
                var extractedPathDir = Path.directory(extractedPath);
                if (FileSystem.exists(extractedPathDir) && !FileSystem.isDirectory(extractedPathDir)) {
                    FileSystem.deleteFile(extractedPathDir);
                }
                if (!FileSystem.exists(extractedPathDir)) {
                    FileSystem.createDirectory(extractedPathDir);
                }
                if (!FileSystem.exists(extractedPath)) {
                    var bytes = app.io.loadData(path, true);
                    File.saveBytes(extractedPath, bytes.toBytes());
                }
                result = loadStreamFile(wavStream, extractedPath);
            }
            else {
                result = loadStreamFile(wavStream, path);
            }
            #else
            var result = loadStreamFile(wavStream, path);
            #end

            if (result != 0) {
                var error:SoloudErrors = result;
                Log.error('audio stream error $error at path $path');
                wavStream.destroy();
                return null;
            }

            length = wavStream.mSampleCount;
            duration = wavStream.getLength();
            numChannels = wavStream.mChannels;
            sampleRate = wavStream.mBaseSamplerate;
        }
        else {
            wav = Wav.create();

            #if android
            var result;
            if (isAndroidAssetPath(path)) {
                // On android, soloud is not capable of directly reading the assets folder files,
                // so we first read the file via clay/sdl and give soloud the raw data directly
                var bytes = app.io.loadData(path, true);
                // Copy the data (and don't hand over ownership): the pointer
                // targets gc-managed memory that soloud must neither keep
                // long-term nor free itself
                result = wav.loadMem(untyped __cpp__('(unsigned char*)&{0}[0]', bytes.buffer), bytes.length, true, false);
            }
            else {
                result = loadFile(wav, path);
            }
            #else
            var result = loadFile(wav, path);
            #end

            if (result != 0) {
                var error:SoloudErrors = result;
                Log.error('audio error $error at path $path');
                wav.destroy();
                return null;
            }

            length = wav.mSampleCount;
            duration = wav.getLength();
            numChannels = wav.mChannels;
            sampleRate = wav.mBaseSamplerate;
        }

        var data = new SoloudAudioData(
            app, {
                id: path,
                isStream: isStream,
                format: format,
                length: length,
                channels: numChannels,
                duration: duration,
                rate: Std.int(sampleRate)
            }
        );
        if (isStream)
            data.wavStream = wavStream;
        else
            data.wav = wav;

        return data;

    }

    static function audioDataFromBytes(app:Clay, id:String, bytes:Uint8Array, format:AudioFormat):AudioData {

        var wav:Wav = untyped __cpp__('NULL');

        var length:Int = 0;
        var duration:Float = 0;
        var numChannels:Int = 1;
        var sampleRate:Float = 0;

        wav = Wav.create();
        // Copy the data (and don't hand over ownership): the pointer targets
        // gc-managed memory that soloud must neither keep long-term nor free
        // itself
        wav.loadMem(untyped __cpp__('(unsigned char*)&{0}[0]', bytes.buffer), bytes.length, true, false);

        length = wav.mSampleCount;
        duration = wav.getLength();
        numChannels = wav.mChannels;
        sampleRate = wav.mBaseSamplerate;

        var data = new SoloudAudioData(
            app, {
                id: id,
                isStream: false,
                format: format,
                length: length,
                channels: numChannels,
                duration: duration,
                rate: Std.int(sampleRate)
            }
        );
        data.wav = wav;

        return data;

    }

}
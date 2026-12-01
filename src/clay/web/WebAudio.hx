package clay.web;

#if js

import clay.audio.AudioData;
import clay.audio.AudioFormat;
import clay.audio.AudioHandle;
import clay.audio.AudioInstance;
import clay.audio.AudioSource;
import clay.audio.AudioState;
import clay.buffers.Float32Array;
import clay.buffers.Uint8Array;

typedef AudioWorkletNode = Dynamic;

// New typedefs for bus system
private typedef WebAudioBus = {
    ready:Bool,
    index:Int,
    // What plays on the bus connects to `gainNode` (its input, always at 1).
    // `outputNode` carries the volume of the bus, after its worklet if any:
    // gainNode -> (worklet) -> outputNode -> master bus input, or the
    // destination for the master bus itself
    gainNode:js.html.audio.GainNode,
    outputNode:js.html.audio.GainNode,
    ?workletNode:AudioWorkletNode,
    ?silentSource:js.html.audio.ConstantSourceNode,
    volume:Float,
    active:Bool,
    name:String,
    ?parameterValues:Array<Float> // Store current parameter values
}

private typedef WebSound = {
    source: AudioSource,
    handle: AudioHandle,
    instance: AudioInstance,
    bus: Int,

    bufferNode: js.html.audio.AudioBufferSourceNode,
    mediaNode: js.html.audio.MediaElementAudioSourceNode,
    mediaElem: js.html.Audio,

    gainNode: js.html.audio.GainNode,
    panNode: js.html.audio.PannerNode,

    ignoreNextEnded: Int,

    state: AudioState,
    loop: Bool,
    pan: Float,
    pitch: Float,
    timeResume: Float,
    timeResumeAppTime: Float,
    ?timePause: Float,

    /** Start of the loop, in seconds */
    loopStart: Float,
    /** End of the loop, in seconds. 0: the end of the sound */
    loopEnd: Float,
    /** Where the sound ends, in seconds. 0: its own end */
    endPosition: Float,
    /** The sound reached its end: the END event that is emitted is not one of its loops */
    over: Bool,
}

@:allow(clay.audio.AudioInstance)
@:allow(clay.audio.AudioSource)
class WebAudio extends clay.base.BaseAudio {

    static inline var HALF_PI:Float = 1.5707;
    static inline var DEFAULT_BUS:Int = 0;

    /**
     * The bus every other bus plays into: a filter or a volume set on it
     * applies to everything that is heard.
     */
    public static inline var MASTER_BUS:Int = DEFAULT_BUS;
    public static inline var MAX_WORKLET_PARAMS:Int = 128;

    var suspended:Bool = false;
    var handleSeq:Int = 0;

    var instances:Map<AudioHandle, WebSound>;
    var buffers:Map<AudioSource, js.html.audio.AudioBuffer>;
    var busses:Map<Int, WebAudioBus>;
    var workletModules:Map<String, Bool>;

    var ignoreEndedSoundsTick0:Array<WebSound> = [];
    var ignoreEndedSoundsTick1:Array<WebSound> = [];

    var pendingBusWorkletCallbacks:Array<Array<()->Void>> = [];

    var workletMessageCallbacks:Array<Dynamic> = [];

    public var context(default, null):js.html.audio.AudioContext;
    public var active(default, null):Bool = false;

    function new(app:Clay) {
        super(app);
        instances = new Map();
        busses = new Map();
        workletModules = new Map();
    }

    override function init() {
        if (!app.config.audio) {
            // No AudioContext is created
            enabled = false;
            Log.debug('Audio / disabled by config');
            return;
        }
        initWebAudio();
        createDefaultBus();
    }

    override function tick(delta:Float) {
        for (handle => sound in instances) {
            if (sound.loop) {
                switch sound.state {
                    default:
                    case PLAYING:
                        // Went back to the start of its loop: told, and the
                        // position is counted from where it is now
                        final time = linearPosition(sound);
                        if (sound.mediaElem == null && time >= loopLimit(sound)) {
                            final position = wrapPosition(sound, time);
                            emitAudioEvent(END, handle);
                            rebase(sound, position);
                        }
                }
            }
        }

        // Just a way to ensure we don't ignore the
        // next onended event on a sound
        // for more than two ticks
        while (ignoreEndedSoundsTick1.length > 0) {
            var sound = ignoreEndedSoundsTick1.shift();
            if (sound.ignoreNextEnded > 0)
                sound.ignoreNextEnded--;
        }
        while (ignoreEndedSoundsTick0.length > 0) {
            var sound = ignoreEndedSoundsTick0.shift();
            ignoreEndedSoundsTick1.push(sound);
        }
    }

    function initWebAudio(sampleRate:Int = 44100) {
        try {
            context = new js.html.audio.AudioContext({
                sampleRate: 44100
            });
        } catch(err:Dynamic) {
            try {
                context = untyped js.Syntax.code('new window.webkitAudioContext()');
            } catch(err:Dynamic) {
                Log.debug('Audio / webaudio / no AudioContext could be created! No audio loading or playback will be available.');
                return;
            }
        }

        if (context == null)
            throw 'Audio / webaudio / no AudioContext could be created, is the Web Audio API supported?';

        var info =
            'channelCount: ${context.destination.channelCount}, ' +
            'channelCountMode: "${context.destination.channelCountMode}", ' +
            'channelInterpretation: "${context.destination.channelInterpretation}", ' +
            'maxChannelCount: ${context.destination.maxChannelCount}, ' +
            'numberOfInputs: ${context.destination.numberOfInputs}, ' +
            'numberOfOutputs: ${context.destination.numberOfOutputs}';

        Log.debug('Audio / webaudio: $context / sampleRate: ${context.sampleRate} / destination: $info');

        active = true;
    }

    override function shutdown():Void {
        if (!enabled)
            return;
        // Clean up all busses
        for (bus in busses) {
            if (bus.workletNode != null) {
                bus.workletNode.disconnect();
            }

            if (bus.silentSource != null) {
                bus.silentSource.stop();
                bus.silentSource.disconnect();
            }

            bus.gainNode.disconnect();
            bus.outputNode.disconnect();
        }
        busses.clear();
        context.close();
    }

    // Bus Management Functions

    function createDefaultBus():Void {
        createBus(DEFAULT_BUS, 1.0);
    }

    public function createBus(index:Int, name:String = "", volume:Float = 1.0):Void {
        if (busses.exists(index)) {
            Log.warning('Audio / Bus $index already exists');
            return;
        }

        var gainNode = context.createGain();
        gainNode.gain.value = 1.0;

        var outputNode = context.createGain();
        outputNode.gain.value = volume;
        gainNode.connect(outputNode);

        if (index == MASTER_BUS) {
            outputNode.connect(context.destination);
        }
        else {
            // Every other bus plays on the master bus
            outputNode.connect(getBusGainNode(MASTER_BUS));
        }

        var bus:WebAudioBus = {
            ready: false,
            index: index,
            gainNode: gainNode,
            outputNode: outputNode,
            workletNode: null,
            silentSource: null,
            volume: volume,
            active: true,
            name: name.length > 0 ? name : 'bus-$index',
            parameterValues: [for (i in 0...MAX_WORKLET_PARAMS) 0.0]
        };

        busses.set(index, bus);
        Log.debug('Audio / Created bus $index: ${bus.name}');
    }

    public function destroyBus(index:Int):Void {
        if (index == DEFAULT_BUS) {
            Log.warning('Audio / Cannot destroy default bus');
            return;
        }

        var bus = busses.get(index);
        if (bus == null) return;

        // Stop all sounds on this bus
        for (handle => sound in instances) {
            if (sound.bus == index) {
                stop(handle);
            }
        }

        // Disconnect and cleanup worklet and silent source
        if (bus.workletNode != null) {
            bus.workletNode.disconnect();
        }

        if (bus.silentSource != null) {
            bus.silentSource.stop();
            bus.silentSource.disconnect();
        }

        bus.gainNode.disconnect();
        bus.outputNode.disconnect();
        busses.remove(index);

        Log.debug('Audio / Destroyed bus $index');
    }

    /**
     * Sets the volume of a bus, applied after the filters of that bus. The
     * volume of the master bus (`MASTER_BUS`) applies to every sound.
     */
    public function setBusVolume(busIndex:Int, volume:Float):Void {
        if (!enabled) return;
        if (busIndex < 0) return;
        getBusGainNode(busIndex); // Creates the bus if needed
        var bus = busses.get(busIndex);
        if (bus == null) return;

        bus.volume = volume;
        if (bus.active)
            bus.outputNode.gain.value = volume;
    }

    public function getBusVolume(busIndex:Int):Float {
        var bus = busses.get(busIndex);
        return bus != null ? bus.volume : 1.0;
    }

    public function setBusActive(busIndex:Int, active:Bool):Void {
        var bus = busses.get(busIndex);
        if (bus == null) return;

        bus.active = active;
        bus.outputNode.gain.value = active ? bus.volume : 0.0;
        Log.debug('Audio / Set bus $busIndex active: $active');
    }

    // Audio Worklet Functions

    public function loadWorkletModule(name:String, url:String, ?callback:(success:Bool)->Void):Void {
        if (workletModules.exists(name)) {
            Log.debug('Audio / Worklet module $name already loaded');
            if (callback != null) callback(true);
            return;
        }

        final promise:js.lib.Promise<Dynamic> = Reflect.field(context, 'audioWorklet').addModule(url).then(function(_) {
            workletModules.set(name, true);
            Log.debug('Audio / Loaded worklet module: $name');
            if (callback != null) callback(true);
        });
        promise.catchError(function(error) {
            Log.error('Audio / Failed to load worklet module $name: $error');
            if (callback != null) callback(false);
        });
    }

    public function attachWorkletToBus(busIndex:Int, workletName:String, ?options:Dynamic, ?onReady:()->Void):Bool {
        var bus = busses.get(busIndex);
        if (bus == null) {
            Log.error('Audio / Bus $busIndex does not exist');
            return false;
        }

        if (!workletModules.exists(workletName)) {
            Log.error('Audio / Worklet module $workletName not loaded');
            return false;
        }

        // Remove existing worklet if any
        if (bus.workletNode != null) {
            bus.workletNode.disconnect();
            // Also disconnect the silent source if it exists
            if (bus.silentSource != null) {
                bus.silentSource.stop();
                bus.silentSource.disconnect();
                bus.silentSource = null;
            }
        }

        try {
            // Create new worklet node
            var workletNode:AudioWorkletNode = js.Syntax.code('new AudioWorkletNode({0}, {1}, {2})', context, workletName, options);

            // Initialize parameters with stored values
            if (bus.parameterValues != null) {
                for (i in 0...MAX_WORKLET_PARAMS) {
                    var param = workletNode.parameters.get('param$i');
                    if (param != null) {
                        param.value = bus.parameterValues[i];
                    }
                }
            }

            // Create a silent constant source to keep the worklet processing
            var silentSource = context.createConstantSource();
            silentSource.offset.value = 0.0; // Silent

            // Create a gain node to sum the bus audio with the silent source
            var sumGain = context.createGain();
            sumGain.gain.value = 1.0;

            // Configure the sumGain to preserve stereo
            sumGain.channelCount = 2;
            sumGain.channelCountMode = js.html.audio.ChannelCountMode.EXPLICIT;
            sumGain.channelInterpretation = js.html.audio.ChannelInterpretation.SPEAKERS;

            // Create a channel merger to ensure the silent source is stereo
            var merger = context.createChannelMerger(2);
            silentSource.connect(merger, 0, 0); // Connect mono to left channel
            silentSource.connect(merger, 0, 1); // Connect mono to right channel

            // Connect the audio chain:
            // 1. Bus gain node -> sumGain
            // 2. Silent source -> merger -> sumGain (stereo)
            // 3. sumGain -> worklet -> output of the bus (its volume)
            bus.gainNode.disconnect();
            bus.gainNode.connect(sumGain);
            merger.connect(sumGain);
            sumGain.connect(workletNode);
            workletNode.connect(bus.outputNode);

            // Start the silent source to keep worklet active
            silentSource.start();

            bus.workletNode = workletNode;
            bus.silentSource = silentSource; // Store reference for cleanup

            workletNode.port.onmessage = (event) -> {
                switch event?.data?.type {
                    case 'trace': trace(event.data);
                    case 'ready': {
                        bus.ready = true;
                        flushBusWorkletReadyCallbacks(busIndex);
                        if (onReady != null) {
                            onReady();
                            onReady = null;
                            // Reply back to let worklet stop firing ready
                            workletNode.port.postMessage({ type: 'ready' });
                        }
                    }
                    case 'addBusFilterWorklet':
                        var i = workletMessageCallbacks.length - 1;
                        while (i >= 0) {
                            final info = workletMessageCallbacks[i];
                            if (info.type == 'addBusFilterWorklet' && info.bus == event.data.bus && info.filterId == event.data.filterId) {
                                workletMessageCallbacks.splice(i, 1);
                                info.callback();
                            }
                            i--;
                        }
                    case null | _:
                }
            };

            Log.debug('Audio / Attached worklet $workletName to bus $busIndex with stereo silent source');
            return true;

        } catch (error:Dynamic) {
            Log.error('Audio / Failed to create worklet node: $error');
            // Restore direct connection on failure
            bus.gainNode.connect(bus.outputNode);
            return false;
        }
    }

    public function detachWorkletFromBus(busIndex:Int):Void {
        var bus = busses.get(busIndex);
        if (bus == null || bus.workletNode == null || !bus.ready) return;

        // Disconnect worklet and silent source
        bus.workletNode.disconnect();

        if (bus.silentSource != null) {
            bus.silentSource.stop();
            bus.silentSource.disconnect();
            bus.silentSource = null;
        }

        // Restore direct connection
        bus.gainNode.disconnect();
        bus.gainNode.connect(bus.outputNode);
        bus.workletNode = null;

        Log.debug('Audio / Detached worklet from bus $busIndex');
    }

    public function sendMessageToWorklet(busIndex:Int, message:Dynamic):Void {
        var bus = busses.get(busIndex);
        if (bus == null || bus.workletNode == null || !bus.ready) return;

        bus.workletNode.port.postMessage(message);
    }

    function flushBusWorkletReadyCallbacks(busIndex:Int):Void {

        var cbs:Array<()->Void> = pendingBusWorkletCallbacks[busIndex];
        if (cbs != null) {
            pendingBusWorkletCallbacks[busIndex] = null;
            for (i in 0...cbs.length) {
                final cb = cbs[i];
                cb();
            }
        }

    }

    public function scheduleWhenBusWorkletReady(busIndex:Int, ready:()->Void):Void {

        var bus = busses.get(busIndex);
        if (bus == null || bus.workletNode == null || !bus.ready) {
            var cbs:Array<()->Void> = pendingBusWorkletCallbacks[busIndex];
            if (cbs == null) {
                cbs = [];
                pendingBusWorkletCallbacks[busIndex] = cbs;
            }
            cbs.push(ready);
        }
        else {
            ready();
        }

    }

    public function setWorkletParameterWhenReady(busIndex:Int, paramName:String, value:Float):Void {
        var bus = busses.get(busIndex);
        if (bus == null || bus.workletNode == null || !bus.ready) {
            scheduleWhenBusWorkletReady(busIndex, () -> {
                setWorkletParameter(busIndex, paramName, value);
            });
        }
        else {
            setWorkletParameter(busIndex, paramName, value);
        }
    }

    public function setWorkletParameter(busIndex:Int, paramName:String, value:Float):Void {
        var bus = busses.get(busIndex);
        if (bus == null || bus.workletNode == null || !bus.ready) return;

        var param = bus.workletNode.parameters.get(paramName);
        if (param != null) {
            param.value = value;

            // Also store the value if it's one of our numbered parameters
            if (StringTools.startsWith(paramName, 'param')) {
                var index = Std.parseInt(paramName.substr(5));
                if (index != null && index >= 0 && index < MAX_WORKLET_PARAMS) {
                    bus.parameterValues[index] = value;
                }
            }
        }
        else {
            Log.warning('Audio / Unknown worklet parameter named "$paramName" for bus $busIndex');
        }
    }

    public function setWorkletParameterByIndexWhenReady(busIndex:Int, paramIndex:Int, value:Float):Void {
        var bus = busses.get(busIndex);
        if (bus == null || bus.workletNode == null || !bus.ready) {
            scheduleWhenBusWorkletReady(busIndex, () -> {
                setWorkletParameterByIndex(busIndex, paramIndex, value);
            });
        }
        else {
            setWorkletParameterByIndex(busIndex, paramIndex, value);
        }
    }

    public function setWorkletParameterByIndex(busIndex:Int, paramIndex:Int, value:Float):Void {
        if (paramIndex < 0 || paramIndex >= MAX_WORKLET_PARAMS) {
            Log.warning('Audio / Parameter index $paramIndex out of range (0-${MAX_WORKLET_PARAMS-1})');
            return;
        }
        setWorkletParameter(busIndex, 'param$paramIndex', value);
    }

    public function getWorkletParameterByIndex(busIndex:Int, paramIndex:Int):Float {
        if (paramIndex < 0 || paramIndex >= MAX_WORKLET_PARAMS) {
            return 0.0;
        }

        var bus = busses.get(busIndex);
        if (bus == null || bus.parameterValues == null) return 0.0;

        return bus.parameterValues[paramIndex];
    }

    // Core Audio Functions

    inline function soundOf(handle:AudioHandle):WebSound {
        return instances.get(handle);
    }

    function getBusGainNode(busIndex:Int):js.html.audio.GainNode {
        var bus = busses.get(busIndex);
        if (bus == null) {
            Log.debug('Audio / Bus $busIndex does not exist, creating it automatically');
            createBus(busIndex); // Auto-create with default parameters
            bus = busses.get(busIndex);
        }
        return bus.gainNode;
    }

    /** How long before it is heard a batch is scheduled: the audio thread must get it in time */
    static inline var BATCH_LEAD:Float = 0.03;

    var batchDepth:Int = 0;

    /** The time of the context everything asked in the current batch is scheduled at */
    var batchTime:Float = 0.0;

    /**
     * Until `endBatch()`, what is asked (sounds started, paused, resumed,
     * their volume or pitch changed) is scheduled at the same time of the
     * audio context, a moment ahead: it is all heard from the same sample
     * on. Sounds started in a batch start together.
     */
    public function beginBatch():Void {

        if (context == null) return;
        if (batchDepth == 0) batchTime = context.currentTime + BATCH_LEAD;
        batchDepth++;

    }

    public function endBatch():Void {

        if (batchDepth > 0) batchDepth--;

    }

    /**
     * The time of the audio context, in seconds: the clock
     * `playScheduled()` refers to.
     */
    public function time():Float {

        return context != null ? context.currentTime : 0.0;

    }

    /**
     * The time positions are counted from: the one of the audio context,
     * or the one the current batch is scheduled at.
     */
    inline function clock():Float {

        return batchDepth > 0 ? batchTime : (context != null ? context.currentTime : 0.0);

    }

    /** The `when` given to Web Audio: now, or the time of the current batch */
    inline function when():Float {

        return batchDepth > 0 ? batchTime : 0;

    }

    /**
     * Positions of a playing sound are counted from here on: its loop, its
     * end or its pitch changed. A sound that is scheduled and did not start
     * yet keeps the time it starts at: nothing of it was played.
     */
    inline function rebase(sound:WebSound, position:Float):Void {

        final now = clock();
        if (now >= sound.timeResumeAppTime) {
            sound.timeResume = position;
            sound.timeResumeAppTime = now;
        }

    }

    /** Where a playing sound would be if it never looped nor ended */
    function linearPosition(sound:WebSound):Float {

        var elapsed = clock() - sound.timeResumeAppTime;
        // Scheduled, not started yet
        if (elapsed < 0) elapsed = 0;
        return sound.timeResume + elapsed * sound.pitch;

    }

    inline function loopEndOf(sound:WebSound):Float {

        final duration = sound.source.getDuration();
        return sound.loopEnd > 0 && sound.loopEnd < duration ? sound.loopEnd : duration;

    }

    /**
     * The position a looping sound goes back from: the end of its loop if
     * it was before it when its position was last set, its own end otherwise
     */
    function loopLimit(sound:WebSound):Float {

        final duration = sound.source.getDuration();
        if (duration <= 0) return Math.POSITIVE_INFINITY;
        final loopEnd = loopEndOf(sound);
        if (loopEnd <= sound.loopStart) return duration;
        return sound.timeResume < loopEnd ? loopEnd : duration;

    }

    /** Brings a position that went past the end of the loop back into it */
    function wrapPosition(sound:WebSound, time:Float):Float {

        final duration = sound.source.getDuration();
        if (duration <= 0) return time;

        final loopEnd = loopEndOf(sound);
        if (sound.loop && loopEnd > sound.loopStart) {
            final limit = loopLimit(sound);
            if (time >= limit) {
                time = sound.loopStart + (time - limit) % (loopEnd - sound.loopStart);
            }
        }
        else if (time > duration) {
            time = duration;
        }
        return time;

    }

    /** Gives a buffer node the loop and the end of its sound */
    function applyRegion(sound:WebSound):Void {

        final node = sound.bufferNode;
        if (node == null) return;

        final duration = sound.source.getDuration();
        final loopEnd = loopEndOf(sound);
        if (loopEnd > sound.loopStart && (sound.loopStart > 0 || loopEnd < duration)) {
            node.loopStart = sound.loopStart;
            node.loopEnd = loopEnd;
        }
        else {
            // The whole buffer
            node.loopStart = 0;
            node.loopEnd = 0;
        }

    }

    /** Schedules the stop of a buffer node at the end position of its sound, if it has one */
    function applyEnd(sound:WebSound):Void {

        final node = sound.bufferNode;
        if (node == null || sound.endPosition <= 0 || sound.pitch <= 0) return;
        if (sound.endPosition >= sound.source.getDuration()) return;
        if (sound.timeResume >= sound.endPosition) return;

        // A loop that ends before takes the sound back: it never gets there
        if (sound.loop && loopEndOf(sound) <= sound.endPosition && sound.timeResume < loopEndOf(sound)) return;

        final start = sound.timeResumeAppTime;
        node.stop(start + (sound.endPosition - sound.timeResume) / sound.pitch);

    }

    /**
     * Plays a sound that starts at the given time of the audio context (see
     * `time()`), to the sample, with its pan, pitch, position and looping
     * set before it is heard. A time that is past starts the sound as soon
     * as possible. A streamed sound starts right away.
     */
    public function playScheduled(source:AudioSource, volume:Float, pan:Float, pitch:Float, position:Float, loop:Bool, busIndex:Int, time:Float):AudioHandle {

        var data:WebAudioData = cast source.data;
        var handle = handleSeq;
        var inst = source.instance(handle);

        if (source.data.isStream) {
            data.mediaElem.play();
            data.mediaElem.volume = 1.0;
            playInstance(handle, source, inst, data, null, volume, loop, busIndex);
        }
        else {
            var start = when();
            if (time > start && time > context.currentTime) start = time;
            playInstance(handle, source, inst, data, playBuffer(data), volume, loop, busIndex, start, position > 0 ? position : 0, pitch, pan);
        }

        handleSeq++;

        return handle;

    }

    /**
     * Sets the part of a sound it loops on, in seconds. `end` <= 0 is the
     * end of the sound. Only for sounds played from memory.
     */
    public function setLoopRegion(handle:AudioHandle, start:Float, end:Float):Void {

        var sound = soundOf(handle);
        if (sound == null || sound.mediaElem != null) return;

        // Where the sound is with the loop it had until now
        final position = positionOf(handle);

        sound.loopStart = start > 0 ? start : 0.0;
        sound.loopEnd = end > 0 ? end : 0.0;

        switch sound.state {
            case PAUSED:
                sound.timePause = position;
            case PLAYING:
                rebase(sound, position);
            default:
        }

        applyRegion(sound);

    }

    /**
     * Makes a sound end when it reaches a position, in seconds. `end` <= 0
     * is the end of the sound. Only for sounds played from memory.
     */
    public function setEndPosition(handle:AudioHandle, end:Float):Void {

        var sound = soundOf(handle);
        if (sound == null || sound.mediaElem != null) return;

        final had = sound.endPosition > 0;
        sound.endPosition = end > 0 ? end : 0.0;

        if (sound.state != PLAYING || sound.bufferNode == null) return;

        if (had) {
            // A stop that is scheduled cannot be taken back: the sound goes on with a new node
            final position = positionOf(handle);
            rebase(sound, position);
            sound.ignoreNextEnded++;
            ignoreEndedSoundsTick0.push(sound);
            stopBuffer(sound);
            playBufferAgain(handle, sound, position);
        }
        else {
            // Counted from where the sound is now
            final position = positionOf(handle);
            rebase(sound, position);
            applyEnd(sound);
        }

    }

    var busAnalysers:Map<Int, js.html.audio.AnalyserNode> = new Map();

    var analyserData:js.lib.Float32Array = null;

    /**
     * The level of a bus: the highest sample of what left it last, after
     * its filters and its volume.
     *
     * A bus only gets something that reads its level once it was asked for.
     */
    public function busLevel(busIndex:Int):Float {

        if (!enabled || context == null) return 0.0;
        if (busIndex < 0) return 0.0;

        var analyser = busAnalysers.get(busIndex);
        if (analyser == null) {
            final bus = busses.get(busIndex);
            if (bus == null) return 0.0;
            analyser = context.createAnalyser();
            analyser.fftSize = 1024;
            bus.outputNode.connect(analyser);
            // A node is only processed when it leads to the destination
            final silent = context.createGain();
            silent.gain.value = 0;
            analyser.connect(silent);
            silent.connect(context.destination);
            busAnalysers.set(busIndex, analyser);
            return 0.0;
        }

        if (analyserData == null) analyserData = new js.lib.Float32Array(1024);
        analyser.getFloatTimeDomainData(analyserData);
        var peak = 0.0;
        for (i in 0...1024) {
            var value:Float = analyserData[i];
            if (value < 0) value = -value;
            if (value > peak) peak = value;
        }
        return peak;

    }

    /**
     * Brings the volume of a sound to a value over a duration
     */
    public function fadeVolume(handle:AudioHandle, volume:Float, duration:Float):Void {

        var sound = soundOf(handle);
        if (sound == null) return;

        final gain = sound.gainNode.gain;
        final start = batchDepth > 0 ? batchTime : context.currentTime;
        gain.cancelScheduledValues(start);
        gain.setValueAtTime(gain.value, start);
        gain.linearRampToValueAtTime(volume, start + (duration > 0 ? duration : 0));

    }

    /**
     * Brings the volume of a bus to a value over a duration
     */
    public function fadeBusVolume(busIndex:Int, volume:Float, duration:Float):Void {

        if (!enabled) return;
        if (busIndex < 0) return;
        getBusGainNode(busIndex); // Creates the bus if needed
        final bus = busses.get(busIndex);
        bus.volume = volume;
        final gain = bus.outputNode.gain;
        final start = batchDepth > 0 ? batchTime : context.currentTime;
        gain.cancelScheduledValues(start);
        gain.setValueAtTime(gain.value, start);
        gain.linearRampToValueAtTime(volume, start + (duration > 0 ? duration : 0));

    }

    function playBuffer(data:WebAudioData):js.html.audio.AudioBufferSourceNode {
        var node = context.createBufferSource();
        node.buffer = data.buffer;
        return node;
    }

    function playBufferAgain(handle:AudioHandle, sound:WebSound, startTime:Float) {
        sound.bufferNode = playBuffer(cast sound.source.data);
        sound.bufferNode.playbackRate.value = sound.pitch;
        sound.bufferNode.connect(sound.panNode);
        sound.bufferNode.loop = sound.loop;
        sound.panNode.connect(sound.gainNode);

        // Route to appropriate bus instead of directly to destination
        var busGain = getBusGainNode(sound.bus);
        sound.gainNode.connect(busGain);

        applyRegion(sound);

        sound.bufferNode.start(when(), startTime);
        applyEnd(sound);
        sound.bufferNode.onended = function() {
            soundEnded(sound);
        };
    }

    function playInstance(
        handle:AudioHandle,
        source:AudioSource,
        inst:AudioInstance,
        data:WebAudioData,
        bufferNode:js.html.audio.AudioBufferSourceNode,
        volume:Float,
        loop:Bool,
        busIndex:Int = DEFAULT_BUS,
        startTime:Float = -1,
        offset:Float = 0,
        pitch:Float = 1,
        panValue:Float = 0
    ) {
        // When the sound starts: now, with the current batch, or at the time it was scheduled at
        final start:Float = startTime >= 0 ? startTime : when();

        var gain = context.createGain();
        var pan = context.createPanner();
        var node: js.html.audio.AudioNode = null;

        gain.gain.value = volume;
        pan.panningModel = js.html.audio.PanningModelType.EQUALPOWER;
        pan.setPosition(Math.cos(-1 * HALF_PI), 0, Math.sin(1 * HALF_PI));

        if (bufferNode != null) {
            node = bufferNode;
            bufferNode.loop = loop;
        }

        if (data.mediaNode != null) {
            node = data.mediaNode;
            data.mediaElem.loop = loop;
        }

        // Route through bus system: source -> pan -> gain -> bus
        node.connect(pan);
        pan.connect(gain);

        var busGain = getBusGainNode(busIndex);
        gain.connect(busGain);

        var sound:WebSound = {
            handle     : handle,
            source     : source,
            instance   : inst,
            bus        : busIndex, // Store bus assignment

            bufferNode : bufferNode,
            mediaNode  : data.mediaNode,
            mediaElem  : data.mediaElem,
            gainNode   : gain,
            panNode    : pan,

            state      : PLAYING,
            loop       : loop,
            pan        : panValue,
            pitch      : pitch,

            ignoreNextEnded : 0,

            timeResumeAppTime : (start > 0 ? start : clock()),
            timeResume        : offset,
            timePause         : null,

            loopStart   : 0.0,
            loopEnd     : 0.0,
            endPosition : 0.0,
            over        : false
        };

        if (panValue != 0) {
            pan.setPosition(
                Math.cos((panValue-1) * HALF_PI),
                0,
                Math.sin((panValue+1) * HALF_PI)
            );
        }

        instances.set(handle, sound);

        // TODO handle paused flag, also why is there a paused flag?
        // when do you ever want to call play with paused as true?

        if (bufferNode != null) {
            if (pitch != 1) bufferNode.playbackRate.value = pitch;
            bufferNode.start(start, offset);
            bufferNode.onended = () -> {
                soundEnded(sound);
            };
        }

        if (data.mediaNode != null) {
            data.mediaElem.play();
            data.mediaElem.onended = () -> {
                soundEnded(sound);
            };
        }
    }

    public function play(source:AudioSource, volume:Float, paused:Bool, busIndex:Int = DEFAULT_BUS):AudioHandle {
        var data:WebAudioData = cast source.data;
        var handle = handleSeq;
        var inst = source.instance(handle);

        if (source.data.isStream) {
            data.mediaElem.play();
            data.mediaElem.volume = 1.0;
            playInstance(handle, source, inst, data, null, volume, false, busIndex);
        } else {
            playInstance(handle, source, inst, data, playBuffer(data), volume, false, busIndex);
        }

        handleSeq++;

        if (paused) {
            pause(handle);
        }

        return handle;
    }

    public function loop(source:AudioSource, volume:Float, paused:Bool, busIndex:Int = DEFAULT_BUS):AudioHandle {
        var data:WebAudioData = cast source.data;
        var handle = handleSeq;
        var inst = source.instance(handle);

        if (source.data.isStream) {
            data.mediaElem.play();
            data.mediaElem.volume = 1.0;
            playInstance(handle, source, inst, data, null, volume, true, busIndex);
        } else {
            playInstance(handle, source, inst, data, playBuffer(data), volume, true, busIndex);
        }

        handleSeq++;

        if (paused) {
            pause(handle);
        }

        return handle;
    }

    function stopBuffer(sound:WebSound) {
        if (batchDepth > 0) {
            // With the rest of the batch: the node is left to play until then
            final node = sound.bufferNode;
            node.onended = () -> {
                node.disconnect();
            };
            node.stop(batchTime);
            sound.bufferNode = null;
            return;
        }
        sound.bufferNode.stop();
        sound.bufferNode.disconnect();
        sound.gainNode.disconnect();
        sound.panNode.disconnect();
        sound.bufferNode = null;
    }

    public function pause(handle:AudioHandle):Void {
        var sound = soundOf(handle);
        if (sound == null)
            return;
        if (sound.state != PLAYING)
            return;

        Log.debug('Audio / pause handle=$handle, ' + sound.source.data.id);

        var timePause = positionOf(handle);
        sound.timePause = timePause;
        sound.state = PAUSED;

        if (sound.bufferNode != null) {
            stopBuffer(sound);
        }
        else if (sound.mediaNode != null) {
            sound.mediaElem.pause();
        }
    }

    public function unPause(handle:AudioHandle):Void {
        var sound = soundOf(handle);
        if (sound == null)
            return;
        if (sound.state != PAUSED)
            return;

        Log.debug('Audio / unpause handle=$handle, ' + sound.source.data.id);

        sound.timeResume = sound.timePause != null ? sound.timePause : 0;
        sound.timeResumeAppTime = clock();

        if (sound.mediaNode == null) {
            playBufferAgain(handle, sound, sound.timePause);
        }
        else {
            sound.mediaElem.play();
        }

        sound.state = PLAYING;
    }

    function soundEnded(sound:WebSound) {
        if (sound.ignoreNextEnded > 0) {
            sound.ignoreNextEnded--;
            return;
        }
        if (sound.state != PAUSED && (sound.state != PLAYING || positionOf(sound.handle) + 0.1 >= (sound.endPosition > 0 && sound.endPosition < sound.source.getDuration() ? sound.endPosition : sound.source.getDuration()))) {
            if (sound.state == PLAYING && instances.get(sound.handle) == sound) {
                // The sound reached its end by itself
                sound.over = true;
                emitAudioEvent(END, sound.handle);
            }
            // A listener of the event may have stopped it already
            if (sound.state != STOPPED) {
                destroySound(sound);
                sound.state = STOPPED;
            }
        }
    }

    function destroySound(sound:WebSound) {
        // No END event here: it is only emitted when a sound reaches its end
        // by itself (see `soundEnded()`), not when it is stopped

        if (sound.bufferNode != null) {
            sound.bufferNode.stop();
            sound.bufferNode.disconnect();
            sound.gainNode.disconnect();
            sound.panNode.disconnect();
            sound.bufferNode = null;
        }

        if (sound.mediaNode != null) {
            sound.mediaElem.pause();
            sound.mediaElem.currentTime = 0;
            sound.mediaNode.disconnect();
            sound.mediaElem = null;
            sound.mediaNode = null;
        }

        if (sound.gainNode != null) {
            sound.gainNode.disconnect();
            sound.gainNode = null;
        }

        if (sound.panNode != null) {
            sound.panNode.disconnect();
            sound.panNode = null;
        }

        if (instances.exists(sound.handle)) {
            instances.remove(sound.handle);
            emitAudioEvent(DESTROYED, sound.handle);
        }
        sound = null;
    }

    public function stop(handle:AudioHandle):Void {
        var sound = soundOf(handle);
        if (sound == null) return;

        if (sound.state != STOPPED)
            Log.debug('Audio / stop handle=$handle' + (sound.source != null && sound.source.data != null ? ', '+sound.source.data.id : ''));

        destroySound(sound);

        sound.state = STOPPED;
    }

    public function volume(handle:AudioHandle, volume:Float):Void {
        var sound = soundOf(handle);
        if (sound == null) return;

        Log.debug('Audio / volume=$volume handle=$handle, ' + sound.source.data.id);

        if (batchDepth > 0) {
            sound.gainNode.gain.setValueAtTime(volume, batchTime);
        }
        else {
            // A fade that is running is replaced
            sound.gainNode.gain.cancelScheduledValues(context.currentTime);
            sound.gainNode.gain.value = volume;
        }
    }

    public function pan(handle:AudioHandle, pan:Float):Void {
        var sound = soundOf(handle);
        if (sound == null)
            return;

        Log.debug('Audio / pan=$pan handle=$handle, ' + sound.source.data.id);

        sound.pan = pan;
        sound.panNode.setPosition(
            Math.cos((pan-1) * HALF_PI),
            0,
            Math.sin((pan+1) * HALF_PI)
        );
    }

    public function pitch(handle:AudioHandle, pitch:Float):Void {
        var sound = soundOf(handle);
        if (sound == null) return;

        Log.debug('Audio / pitch=$pitch handle=$handle, ' + sound.source.data.id);

        if (sound.mediaNode == null) {
            var position = positionOf(handle);
            sound.pitch = pitch;
            if (sound.state == PLAYING) {
                // The position is counted from here on at the new pitch
                rebase(sound, position);
            }
        }

        if (sound.bufferNode != null) {
            if (batchDepth > 0) {
                sound.bufferNode.playbackRate.setValueAtTime(pitch, batchTime);
            }
            else {
                sound.bufferNode.playbackRate.value = pitch;
            }
        }
        else if (sound.mediaNode != null) {
            // Pitch not supported on streamed sounds
        }
    }

    public function position(handle:AudioHandle, time:Float):Void {
        var sound = soundOf(handle);
        if (sound == null) return;

        Log.debug('Audio / position=$time handle=$handle, ' + sound.source.data.id);

        if (sound.state == PAUSED) {
            sound.timePause = time;
        }
        else {
            sound.timeResume = time;
            sound.timeResumeAppTime = clock();

            if (sound.bufferNode != null) {
                sound.ignoreNextEnded++;
                ignoreEndedSoundsTick0.push(sound);
                stopBuffer(sound);
                playBufferAgain(handle, sound, time);
            }
            else {
                sound.mediaElem.currentTime = time;
            }
        }
    }

    public function volumeOf(handle:AudioHandle):Float {
        var sound = soundOf(handle);
        if (sound == null) return 0.0;

        return sound.gainNode.gain.value;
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

    public function positionOf(handle:AudioHandle):Float {
        var sound = soundOf(handle);
        if (sound == null) return 0.0;

        if (sound.mediaElem == null) {
            switch sound.state {
                case INVALID | STOPPED:
                    return 0.0;
                case PLAYING | PAUSED:
                    if (sound.state == PAUSED) return sound.timePause;
                    var time = wrapPosition(sound, linearPosition(sound));
                    // A sound with an end position stops there
                    if (sound.endPosition > 0 && sound.timeResume < sound.endPosition && time > sound.endPosition
                        && !(sound.loop && loopEndOf(sound) <= sound.endPosition && sound.timeResume < loopEndOf(sound))) {
                        time = sound.endPosition;
                    }
                    return time;
            }
        }
        else {
            return sound.mediaElem.currentTime;
        }

        return 0.0;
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

        // The position before the change: a looping sound wraps it
        var position = positionOf(handle);

        sound.loop = loop;

        if (sound.bufferNode != null) {
            sound.bufferNode.loop = loop;
        }
        if (sound.mediaElem != null) {
            sound.mediaElem.loop = loop;
        }
        else {
            switch sound.state {
                case PAUSED:
                    sound.timePause = position;
                case PLAYING:
                    rebase(sound, position);
                default:
            }
        }
    }

    public function instanceOf(handle:AudioHandle):AudioInstance {
        var sound = soundOf(handle);
        if (sound == null) return null;

        return sound.instance;
    }

    public function suspend():Void {
        if (!active)
            return;
        if (suspended)
            return;

        suspended = true;
        active = false;
        context.suspend();
    }

    public function resume():Void {
        if (active)
            return;
        if (!suspended)
            return;

        suspended = false;
        active = true;
        context.resume();
    }

    // Additional utility methods for bus system
    public function getSoundBus(handle:AudioHandle):Int {
        var sound = soundOf(handle);
        return sound != null ? sound.bus : -1;
    }

    public function moveSoundToBus(handle:AudioHandle, newBusIndex:Int):Bool {
        var sound = soundOf(handle);
        if (sound == null) return false;

        var newBus = busses.get(newBusIndex);
        if (newBus == null) return false;

        // Reconnect to new bus
        sound.gainNode.disconnect();
        sound.gainNode.connect(newBus.gainNode);
        sound.bus = newBusIndex;

        Log.debug('Audio / Moved sound $handle to bus $newBusIndex');
        return true;
    }

    public function listBusses():Array<Int> {
        return [for (busIndex in busses.keys()) busIndex];
    }

    public function getBusName(busIndex:Int):String {
        var bus = busses.get(busIndex);
        return bus != null ? bus.name : "";
    }

    public function createBusFilter(
        uri:String,
        busIndex:Int,
        createFunc:(busIndex:Int, instanceId:Int)->Void,
        destroyFunc:(busIndex:Int, instanceId:Int)->Void
    ):Void {
        // Ensure bus exists before creating filter
        if (!busses.exists(busIndex)) {
            Log.debug('Audio / Bus $busIndex does not exist for filter, creating it automatically');
            createBus(busIndex);
        }

        loadWorkletModule('bus-worklet', uri, success -> {
            if (success) {
                if (attachWorkletToBus(busIndex, 'bus-worklet', {}, () -> {
                    Log.debug('Audio / Worklet attached to bus #$busIndex is now ready!');
                    createFunc(busIndex, busIndex);
                })) {
                }
                else {
                    Log.error('Audio / Failed to attach worklet to bus #$busIndex');
                }
            }
            else {
                Log.error('Audio / Failed to load create bus filter #$busIndex');
            }
        });

        // TODO destroy?
    }

    public function addBusFilterWorklet(busIndex:Int, filterId:Int, workletClass:Class<Any>, workletReady:()->Void):Void {
        // Ensure bus exists before adding filter worklet
        if (!busses.exists(busIndex)) {
            Log.debug('Audio / Bus $busIndex does not exist for filter worklet, creating it automatically');
            createBus(busIndex);
        }

        final bus = busses.get(busIndex);
        if (bus == null) {
            Log.error('Audio / Cannot add bus filter worklet: bus #$busIndex creation failed');
            return;
        }
        if (bus.workletNode == null) {
            Log.error('Audio / Cannot add bus filter worklet: bus #$busIndex has no worklet node');
            return;
        }

        final message = {
            type: "addBusFilterWorklet",
            bus: busIndex,
            filterId: filterId,
            workletClass: Type.getClassName(workletClass),
        };

        if (workletReady != null) {
            workletMessageCallbacks.push({
                type: "addBusFilterWorklet",
                bus: busIndex,
                filterId: filterId,
                callback: workletReady
            });
        }
        bus.workletNode.port.postMessage(message);

    }

    public function destroyBusFilterWorklet(busIndex:Int, filterId:Int):Void {
        final bus = busses.get(busIndex);
        if (bus == null) {
            Log.warning('Audio / Cannot destroy bus filter worklet: bus #$busIndex does not exist');
            return;
        }
        if (bus.workletNode == null) {
            Log.warning('Audio / Cannot destroy bus filter worklet: bus #$busIndex has no worklet node');
            return;
        }

        final message = {
            type: "destroyBusFilterWorklet",
            bus: busIndex,
            filterId: filterId
        };
        bus.workletNode.port.postMessage(message);
    }

    // Optional: Helper function to ensure a bus exists
    private function ensureBusExists(busIndex:Int):Bool {
        if (!busses.exists(busIndex)) {
            Log.debug('Audio / Auto-creating bus $busIndex');
            createBus(busIndex);
            return busses.exists(busIndex);
        }
        return true;
    }

/// Data API

    override function loadData(path:String, isStream:Bool, format:AudioFormat, async:Bool = false, ?callback:(data:AudioData)->Void):AudioData {
        if (path == null)
            throw 'path is null!';

        if (!active) {
            Log.error('Audio / WebAudio context unavailable');
            if (callback != null) {
                Immediate.push(() -> {
                    callback(null);
                });
            }
            return null;
        }

        if (isStream) {
            loadDataFromStream(path, format, callback);
            return null;
        }

        loadDataFromSound(path, format, callback);
        return null;
    }

    public function dataFromBytes(id:String, bytes:Uint8Array, ?format:AudioFormat, ?callback:(data:AudioData)->Void):Void {
        if (!active) {
            if (callback != null) {
                Immediate.push(() -> {
                    callback(null);
                });
            }
            return;
        }

        if (id == null)
            throw 'id is null!';
        if (bytes == null)
            throw 'bytes is null!';

        context.decodeAudioData(bytes.buffer, function(buffer:js.html.audio.AudioBuffer) {
            var data = new WebAudioData(app, buffer, null, null, {
                id         : id,
                isStream   : false,
                format     : format,
                length     : buffer.length,
                channels   : buffer.numberOfChannels,
                duration   : buffer.duration,
                rate       : Std.int(buffer.sampleRate)
            });

            if (callback != null) {
                Immediate.push(() -> {
                    callback(data);
                });
            }
        }, function() {
            Log.error('Audio / failed to decode audio for `$id`');
            if (callback != null) {
                Immediate.push(() -> {
                    callback(null);
                });
            }
        });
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
            // Create AudioBuffer with the specified parameters
            var buffer = context.createBuffer(channels, sampleFrames, sampleRate);

            if (interleaved) {
                // Handle interleaved data: LRLRLR... for stereo
                for (channel in 0...channels) {
                    var channelData = buffer.getChannelData(channel);
                    for (frame in 0...sampleFrames) {
                        var sampleIndex = frame * channels + channel;
                        if (sampleIndex < pcmData.length) {
                            channelData[frame] = pcmData[sampleIndex];
                        } else {
                            channelData[frame] = 0.0; // Fill with silence if not enough data
                        }
                    }
                }
            } else {
                // Handle planar data: LLL...RRR... for stereo
                var samplesPerChannel = Std.int(pcmData.length / channels);
                for (channel in 0...channels) {
                    var channelData = buffer.getChannelData(channel);
                    var channelOffset = channel * samplesPerChannel;
                    for (frame in 0...sampleFrames) {
                        var sampleIndex = channelOffset + frame;
                        if (sampleIndex < pcmData.length) {
                            channelData[frame] = pcmData[sampleIndex];
                        } else {
                            channelData[frame] = 0.0; // Fill with silence if not enough data
                        }
                    }
                }
            }

            var data = new WebAudioData(app, buffer, null, null, {
                id         : id,
                isStream   : false,
                format     : format,
                length     : buffer.length,
                channels   : buffer.numberOfChannels,
                duration   : buffer.duration,
                rate       : Std.int(buffer.sampleRate)
            });

            Log.debug('Audio / Created AudioData from PCM: $id ($channels channels, $sampleFrames frames, ${sampleRate}Hz, ${interleaved ? "interleaved" : "planar"})');

            if (callback != null) {
                Immediate.push(() -> {
                    callback(data);
                });
            }

            return data;

        } catch (error:Dynamic) {
            Log.error('Audio / Failed to create audio buffer from PCM data for `$id`: $error');
            if (callback != null) {
                Immediate.push(() -> {
                    callback(null);
                });
            }
        }

        return null;
    }

    function handleSourceDestroyed(source:AudioSource):Void {
        //
    }

    function handleInstanceDestroyed(handle:AudioHandle):Void {
        stop(handle);
    }

/// Internal

    function loadDataFromSound(path:String, format:AudioFormat, ?callback:(data:AudioData)->Void):Void {
        app.io.loadData(path, true, function(bytes) {
            if (bytes != null) {
                dataFromBytes(path, bytes, format, callback);
            }
            else {
                if (callback != null) {
                    Immediate.push(() -> {
                        callback(null);
                    });
                }
            }
        });
    }

    function loadDataFromStream(path:String, format:AudioFormat, ?callback:(data:AudioData)->Void):Void {
        // Create audio element
        var element = new js.html.Audio(path);
        element.autoplay = false;
        element.controls = false;
        element.preload = 'auto';

        element.onerror = function(err) {
            var error = switch(element.error.code) {
                case 1: 'MEDIA_ERR_ABORTED';
                case 2: 'MEDIA_ERR_NETWORK';
                case 3: 'MEDIA_ERR_DECODE';
                case 4: 'MEDIA_ERR_SRC_NOT_SUPPORTED';
                case 5: 'MEDIA_ERR_ENCRYPTED';
                case _: 'unknown error';
            }

            Log.error('Audio / failed to load `$path` as stream : `$error`');
            if (callback != null) {
                Immediate.push(() -> {
                    callback(null);
                });
            }
        };

        element.onloadedmetadata = function(_) {
            var node = context.createMediaElementSource(element);

            // Web Audio works with 32 bit IEEE float samples
            var bytesPerSample = 2; // this is for 16, though
            var rate = Std.int(context.sampleRate);
            var channels = node.channelCount;

            var sampleFrames = rate * channels * bytesPerSample;
            var length = Std.int(element.duration * sampleFrames);

            var data = new WebAudioData(app, null, node, element, {
                id         : path,
                isStream   : true,
                format     : format,
                length     : length,
                channels   : channels,
                rate       : rate,
                duration   : element.duration
            });

            if (callback != null) {
                Immediate.push(() -> {
                    callback(data);
                });
            }
        };
    }
}

private class WebAudioData extends AudioData {

    public var buffer: js.html.audio.AudioBuffer;
    public var mediaNode: js.html.audio.MediaElementAudioSourceNode;
    public var mediaElem: js.html.Audio;

    inline public function new(
        app:Clay,
        ?buffer:js.html.audio.AudioBuffer,
        ?mediaNode:js.html.audio.MediaElementAudioSourceNode,
        ?mediaElem:js.html.Audio,
        options:AudioDataOptions
    ) {
        this.buffer = buffer;
        this.mediaNode = mediaNode;
        this.mediaElem = mediaElem;

        super(app, options);
    }

    override public function destroy() {
        buffer = null;
        mediaNode = null;
        mediaElem = null;

        super.destroy();
    }
}

#end
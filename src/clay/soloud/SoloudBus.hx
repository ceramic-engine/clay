package clay.soloud;

import soloud.Bus;

@:allow(clay.soloud.SoloudAudio)
class SoloudBus {

    @:unreflective public var bus(default, null):Bus;

    /**
     * The voice handle of this bus: the one it got when it started playing,
     * on the engine for the master bus, on the master bus for the others.
     */
    public var soloudHandle:Int = -1;

    /**
     * The volume of this bus, applied after its filters
     */
    public var volume:Float = 1.0;

    /**
     * Whether the engine keeps the level of this bus (see `busLevel()`)
     */
    public var metered:Bool = false;

    public function new() {
        this.bus = Bus.create();
    }

    public function destroy() {
        bus.destroy();
        bus = untyped __cpp__('NULL');
    }

}

package clay;

import clay.buffers.Uint8Array;

class PremultiplyAlpha {

    // On cpp, these loops allocate nothing, so they would never reach a GC
    // safe point by themselves: run on a background thread over a large
    // image, they would hold back a collection, and with it every other
    // thread, until they are done. They let the collector in every 16384
    // pixels instead.

    public static function premultiplyAlpha(pixels:Uint8Array) {

        var count = pixels.length;
        var index = 0;

        while (index < count) {

            var r = pixels[index+0];
            var g = pixels[index+1];
            var b = pixels[index+2];
            var a = pixels[index+3] / 255.0;

            pixels[index+0] = Std.int(r*a);
            pixels[index+1] = Std.int(g*a);
            pixels[index+2] = Std.int(b*a);

            index += 4;

            #if cpp
            if ((index & 0xFFFF) == 0) cpp.vm.Gc.safePoint();
            #end

        }

    }

    public static function reversePremultiplyAlpha(pixels:Uint8Array) {

        var count = pixels.length;
        var index = 0;

        while (index < count) {

            var r = pixels[index+0];
            var g = pixels[index+1];
            var b = pixels[index+2];
            var a = pixels[index+3] / 255.0;

            if (a > 0) {
                pixels[index+0] = Std.int(r/a);
                pixels[index+1] = Std.int(g/a);
                pixels[index+2] = Std.int(b/a);
            }

            index += 4;

            #if cpp
            if ((index & 0xFFFF) == 0) cpp.vm.Gc.safePoint();
            #end

        }

    }

}
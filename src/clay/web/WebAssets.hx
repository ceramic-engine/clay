package clay.web;

import clay.base.BaseAssets;
import clay.buffers.Uint8Array;
#if ceramic
import ceramic.Path;
#else
import haxe.io.Path;
#end


class WebAssets extends BaseAssets {

    #if clay_web_use_electron_pngjs
    var testedElectronPngjsAvailability:Bool = false;
    var electronRemote:Dynamic = null;
    var pngjs:Dynamic = null;
    #end

    override function isSynchronous():Bool {

        return false;

    }

    override function loadImage(path:String, components:Int = 4, async:Bool = false, ?callback:(image:Image)->Void):Image {

        if (path == null)
            throw 'Image path is null!';

        var ext = Path.extension(path);

        #if clay_web_use_electron_pngjs
        bindElectronPngjs();

        if (pngjs != null && ext == 'png' && !async) {

            if (app.io.isSynchronous()) {
                var bytes = app.io.loadData(path, true);
                if (bytes == null) {
                    if (callback != null) {
                        Immediate.push(() -> {
                            callback(null);
                        });
                    }
                    return null;
                }
                var image = decodePngWithPngjs(bytes);
                if (callback != null) {
                    Immediate.push(() -> {
                        callback(image);
                    });
                }
                return image;
            }
            else {
                app.io.loadData(path, true, function(bytes) {
                    if (bytes == null) {
                        if (callback != null) {
                            Immediate.push(() -> {
                                callback(null);
                            });
                        }
                    }
                    else {
                        var image = decodePngWithPngjs(bytes);
                        if (callback != null) {
                            Immediate.push(() -> {
                                callback(image);
                            });
                        }
                    }
                });
                return null;
            }
        }

        #end

        #if !clay_web_no_worker_decode
        if (async && decodesInWorker()) {
            // An asynchronous load: the file is read without holding the main thread,
            // and decoded in a worker. The pixels are the same as below
            loadImageInWorker(path, ext, callback);
            return null;
        }
        #end

        app.io.loadData(path, true, function(bytes) {

            if (bytes == null) {
                if (callback != null) {
                    Immediate.push(() -> {
                        callback(null);
                    });
                }
                return;
            }

            imageFromBytesUsingImageElement(bytes, ext, 4, function(image) {
                if (callback != null) {
                    Immediate.push(() -> {
                        callback(image);
                    });
                }
            });
        });
        return null;

    }

    #if !clay_web_no_worker_decode

/// Decoding in a worker

    /**
     * Whether asynchronous image loads are decoded in a worker, away from the main thread
     * (`loadImage` with `async`). A synchronous load never is.
     *
     * The worker gives the same pixels as the main thread does (`imageFromBytesUsingImageElement`):
     * both let the browser decode the file, draw it on a 2D canvas and read the canvas back.
     * That was compared, byte by byte, on the engine of Electron (Chromium), so it is on
     * by default inside Electron only. Elsewhere `-D clay_web_worker_decode` turns it on,
     * and `-D clay_web_no_worker_decode` removes it everywhere. It can also be set at run time.
     */
    public var workerDecode:Null<Bool> = null;

    var decodeWorker:Dynamic = null;

    var decodeWorkerFailed:Bool = false;

    var decodeWorkerNextId:Int = 1;

    var decodeWorkerPending:Map<Int, {done:(image:Image)->Void, fallback:()->Void}> = new Map();

    /** The source of the worker: it answers each message with the pixels of one image. */
    static var DECODE_WORKER_SOURCE:String = "
        self.onmessage = function(event) {
            var job = event.data;
            var blob = new Blob([job.bytes], { type: job.mime });
            createImageBitmap(blob).then(function(bitmap) {
                var width = bitmap.width;
                var height = bitmap.height;
                var widthActual = job.pot ? nearestPowerOfTwo(width) : width;
                var heightActual = job.pot ? nearestPowerOfTwo(height) : height;
                var canvas = new OffscreenCanvas(widthActual, heightActual);
                var context = canvas.getContext('2d');
                context.clearRect(0, 0, widthActual, heightActual);
                context.drawImage(bitmap, 0, 0, width, height);
                bitmap.close();
                var pixels = context.getImageData(0, 0, widthActual, heightActual).data;
                self.postMessage({ id: job.id, width: width, height: height, widthActual: widthActual, heightActual: heightActual, pixels: pixels.buffer }, [pixels.buffer]);
            }).catch(function(error) {
                self.postMessage({ id: job.id, error: String(error) });
            });
        };
        function nearestPowerOfTwo(value) {
            value--;
            value |= value >> 1;
            value |= value >> 2;
            value |= value >> 4;
            value |= value >> 8;
            value |= value >> 16;
            value++;
            return value;
        }
    ";

    function decodesInWorker():Bool {

        if (decodeWorkerFailed)
            return false;

        if (workerDecode != null)
            return workerDecode;

        #if clay_web_worker_decode
        return true;
        #else
        // Inside Electron: the engine the pixels were compared on
        return js.Syntax.code("(typeof process !== 'undefined' && process.versions != null && process.versions.electron != null)");
        #end

    }

    /** The worker, created at the first image, or null where it cannot be. */
    function bindDecodeWorker():Dynamic {

        if (decodeWorker == null && !decodeWorkerFailed) {
            try {
                var supported:Bool = js.Syntax.code("(typeof Worker !== 'undefined' && typeof OffscreenCanvas !== 'undefined' && typeof createImageBitmap !== 'undefined' && typeof Blob !== 'undefined' && typeof URL !== 'undefined')");
                if (!supported)
                    throw 'not supported';
                var url:String = js.Syntax.code("URL.createObjectURL(new Blob([{0}], { type: 'text/javascript' }))", DECODE_WORKER_SOURCE);
                decodeWorker = js.Syntax.code("new Worker({0})", url);
                decodeWorker.onmessage = function(event:Dynamic) {
                    var data:Dynamic = event.data;
                    var pending = decodeWorkerPending.get(data.id);
                    if (pending == null)
                        return;
                    decodeWorkerPending.remove(data.id);
                    if (data.error != null || data.pixels == null) {
                        // What the worker could not decode is given to the main thread, as before
                        pending.fallback();
                        return;
                    }
                    var image:Image = {
                        width: data.width,
                        height: data.height,
                        widthActual: data.widthActual,
                        heightActual: data.heightActual,
                        sourceBitsPerPixel: 4,
                        bitsPerPixel: 4,
                        pixels: new Uint8Array(data.pixels)
                    };
                    pending.done(image);
                };
                decodeWorker.onerror = function(event:Dynamic) {
                    // The worker itself failed (it could not be started, for instance): everything
                    // that waits for it, and every load from now on, goes through the main thread
                    decodeWorkerFailed = true;
                    var waiting = [for (pending in decodeWorkerPending) pending];
                    decodeWorkerPending = new Map();
                    for (pending in waiting)
                        pending.fallback();
                };
            }
            catch (e:Dynamic) {
                decodeWorker = null;
                decodeWorkerFailed = true;
            }
        }

        return decodeWorker;

    }

    /**
     * Decodes the bytes of an image file in the worker, and calls `done` with the image
     * (padded to a power of two when `pot` is true, as `imageFromBytesUsingImageElement` does).
     * `bytes` is given to the worker and is empty afterwards. When the worker is not available
     * or fails on this file, `fallback` is called instead, with nothing decoded.
     */
    public function imageFromBytesInWorker(bytes:Uint8Array, ext:String, pot:Bool, done:(image:Image)->Void, fallback:()->Void):Void {

        var worker = bindDecodeWorker();
        if (worker == null) {
            fallback();
            return;
        }

        var id = decodeWorkerNextId++;
        decodeWorkerPending.set(id, { done: done, fallback: fallback });
        var mime = switch ext.toLowerCase() {
            case 'jpg' | 'jpeg': 'image/jpeg';
            case 'gif': 'image/gif';
            case 'webp': 'image/webp';
            case _: 'image/png';
        }
        try {
            var buffer:js.lib.ArrayBuffer = (cast bytes : js.lib.Uint8Array).buffer;
            js.Syntax.code("{0}.postMessage({ id: {1}, bytes: {2}, mime: {3}, pot: {4} }, [{2}])", worker, id, buffer, mime, pot && POT);
        }
        catch (e:Dynamic) {
            decodeWorkerPending.remove(id);
            fallback();
        }

    }

    function loadImageInWorker(path:String, ext:String, callback:(image:Image)->Void):Void {

        var finish = function(image:Image) {
            if (callback != null) {
                Immediate.push(() -> {
                    callback(image);
                });
            }
        };

        readImageFile(path, function(bytes) {

            if (bytes == null) {
                finish(null);
                return;
            }

            // (the bytes move to the worker: they are read again if it gives up)
            imageFromBytesInWorker(bytes, ext, true, finish, function() {
                // The main thread decodes it, as a load without a worker does
                readImageFile(path, function(again) {
                    if (again == null) {
                        finish(null);
                        return;
                    }
                    imageFromBytesUsingImageElement(again, ext, 4, finish);
                });
            });

        });

    }

    /**
     * Reads a file without holding the main thread, and calls `done` with its bytes in a buffer
     * of their own (they can be given to a worker), or with null.
     */
    function readImageFile(path:String, done:(bytes:Uint8Array)->Void):Void {

        #if clay_web_use_electron_fs
        if (!StringTools.startsWith(path, 'http://') && !StringTools.startsWith(path, 'https://')) {
            // The file system of the page itself when it has one (no message to the main process),
            // else the one of the main process
            var fs:Dynamic = null;
            try {
                fs = js.Syntax.code("(typeof require === 'function') ? require('fs') : null");
            }
            catch (e:Dynamic) {}
            #if clay_web_use_electron_pngjs
            if (fs == null) {
                bindElectronPngjs();
                if (electronRemote != null)
                    fs = js.Syntax.code("{0}.require('fs')", electronRemote);
            }
            #end
            if (fs != null) {
                fs.readFile(path, function(err:Dynamic, result:Dynamic) {
                    if (err != null || result == null) {
                        Log.error('failed to read file at path $path: ' + err);
                        done(null);
                        return;
                    }
                    // Copy the data: a node buffer may share its memory with others
                    var length:Int = result.length;
                    var data = new Uint8Array(length);
                    var copied = false;
                    try {
                        js.Syntax.code("{0}.set({1})", data, result);
                        copied = true;
                    }
                    catch (e:Dynamic) {}
                    if (!copied) {
                        for (i in 0...length) {
                            data[i] = js.Syntax.code("{0}[{1}]", result, i);
                        }
                    }
                    done(data);
                });
                return;
            }
        }
        #end

        // (over the network, the bytes come in a buffer of their own already)
        app.io.loadData(path, true, true, done);

    }

    #end

    #if clay_web_use_electron_pngjs

    public function decodePngWithPngjs(bytes:Uint8Array, pot:Bool = true):Image {

        try {
            var Buffer = js.Syntax.code("{0}.require('buffer').Buffer", electronRemote);
            var pngjsInfo = pngjs.PNG.sync.read(Buffer.from(bytes));

            var widthActual = pot ? nearestPowerOfTwo(pngjsInfo.width) : pngjsInfo.width;
            var heightActual = pot ? nearestPowerOfTwo(pngjsInfo.height) : pngjsInfo.height;

            // Copy data and get rid of nodejs buffer
            var bufferData = pngjsInfo.data;
            var pngjsData = new Uint8Array(bufferData.length);
            for (i in 0...bufferData.length) {
                pngjsData[i] = js.Syntax.code("{0}[{1}]", bufferData, i);
            }

            var imageBytes = paddedBytesFromPixels(pngjsInfo.width, pngjsInfo.height, widthActual, heightActual, pngjsData);

            var image:Image = {
                width: pngjsInfo.width,
                height: pngjsInfo.height,
                widthActual: widthActual,
                heightActual: heightActual,
                sourceBitsPerPixel: 4,
                bitsPerPixel: 4,
                pixels: imageBytes
            };

            imageBytes = null;
            bufferData = null;

            return image;

        }
        catch (e:Dynamic) {
            Log.error('failed to decode png: $e');
        }

        return null;

    }

    #end

    /** Create an image info (padded to POT) from a given Canvas or Image element. */
    public function decodeImageFromElement(elem:js.html.ImageElement, pot:Bool = true):Image {

        var widthActual = pot ? nearestPowerOfTwo(elem.width) : elem.width;
        var heightActual = pot ? nearestPowerOfTwo(elem.height) : elem.height;
        var imageBytes = paddedBytesFromElement(elem.width, elem.height, widthActual, heightActual, elem);

        var image:Image = {
            width: elem.width,
            height: elem.height,
            widthActual: widthActual,
            heightActual: heightActual,
            sourceBitsPerPixel: 4,
            bitsPerPixel: 4,
            pixels: imageBytes
        };

        imageBytes = null;

        return image;

    }

    public function imageFromBytes(bytes:Uint8Array, ext:String, components:Int = 4, pot:Bool = true, ?callback:(image:Image)->Void):Image {

        #if clay_web_use_electron_pngjs
        bindElectronPngjs();

        if (pngjs != null && ext == 'png' && components == 4) {
            var image = decodePngWithPngjs(bytes, pot);
            callback(image);
            return image;
        }
        else {
        #end
            return imageFromBytesUsingImageElement(bytes, ext, components, pot, callback);
        #if clay_web_use_electron_pngjs
        }
        #end

    }

    public function imageFromBytesUsingImageElement(bytes:Uint8Array, ext:String, components:Int = 4, pot:Bool = true, ?callback:(image:Image)->Void):Image {

        if (bytes == null)
            throw 'Image bytes are null!';

        // Convert to a binary string
        var str = '', i = 0, len = bytes.length;
        while (i < len) str += String.fromCharCode(bytes[i++] & 0xff);

        var b64 = js.Browser.window.btoa(str);
        var src = 'data:image/$ext;base64,$b64';

        // Convert to an image element
        var img = new js.html.Image();

        img.onload = function(_) {
            var image = decodeImageFromElement(img, pot);
            if (callback != null) {
                Immediate.push(() -> {
                    callback(image);
                });
            }
        }

        img.onerror = function(e) {
            Log.error('failed to load image from bytes, on error: $e');
        }

        img.src = src;

        return null;

    }

    /** Return PNG data from the given pixels */
    public function pixelsToPngData(width:Int, height:Int, pixels:Uint8Array, ?callback:(data:Uint8Array)->Void):Void {

        var tmpCanvas = js.Browser.document.createCanvasElement();

        tmpCanvas.width = width;
        tmpCanvas.height = height;

        var tmpContext = tmpCanvas.getContext2d();
        tmpContext.clearRect(0, 0, tmpCanvas.width, tmpCanvas.height);

        var imageBytes = null;
        var pixels = new js.lib.Uint8ClampedArray(pixels.buffer);
        var imgdata = tmpContext.createImageData(width, height);
        imgdata.data.set(pixels);

        try {

            // Store the data in it first
            tmpContext.putImageData(imgdata, 0, 0);

            // Extract png data
            tmpCanvas.toBlob(function(blob:Dynamic) {
                blob.arrayBuffer().then(function(buffer:js.lib.ArrayBuffer) {

                    // Get final Uint8Array
                    var pngData = clay.buffers.Uint8Array.fromBuffer(buffer, 0, buffer.byteLength);
                    callback(pngData);

                    // Cleanup
                    tmpCanvas = null;
                    tmpContext = null;
                    imgdata = null;
                });
            }, 'image/png');

        }
        catch (e:Dynamic) {

            throw e;

        }

    }

    /** Return a padded array of bytes from raw image pixels */
    public function paddedBytesFromPixels(width:Int, height:Int, widthPadded:Int, heightPadded:Int, source:Uint8Array):Uint8Array {

        var tmpCanvas = js.Browser.document.createCanvasElement();

        tmpCanvas.width = widthPadded;
        tmpCanvas.height = heightPadded;

        var tmpContext = tmpCanvas.getContext2d();
        tmpContext.clearRect(0, 0, tmpCanvas.width, tmpCanvas.height);

        var imageBytes = null;
        var pixels = new js.lib.Uint8ClampedArray(source.buffer);
        var imgdata = tmpContext.createImageData(width, height);
        imgdata.data.set(pixels);

        try {

            // Store the data in it first
            tmpContext.putImageData(imgdata, 0, 0);
            // Then bring out the full size
            imageBytes = tmpContext.getImageData(0, 0, tmpCanvas.width, tmpCanvas.height);

        }
        catch (e:Dynamic) {

            throw e;

        }

        // Cleanup
        tmpCanvas = null;
        tmpContext = null;
        imgdata = null;

        return Uint8Array.fromView(imageBytes.data);

    }

    /** Return a padded array of bytes from an image/canvas element. */
    public function paddedBytesFromElement(width:Int, height:Int, widthPadded:Int, heightPadded:Int, source:js.html.ImageElement):Uint8Array {

        var tmpCanvas = js.Browser.document.createCanvasElement();

        tmpCanvas.width = widthPadded;
        tmpCanvas.height = heightPadded;

        var tmpContext = tmpCanvas.getContext2d();
        tmpContext.clearRect(0, 0, tmpCanvas.width, tmpCanvas.height);
        tmpContext.drawImage(source, 0, 0, width, height);

        var imageBytes = null;

        try {

            imageBytes = tmpContext.getImageData(0, 0, tmpCanvas.width, tmpCanvas.height);

        }
        catch (e:Dynamic) {

            var tips = '- textures served from file:/// throw security errors\n';
                tips += '- textures served over http:// work for cross origin byte requests';

            Log.info(tips);
            throw e;

        }

        // Cleanup
        tmpCanvas = null;
        tmpContext = null;

        return Uint8Array.fromView(imageBytes.data);

    }

/// Internal

    #if clay_web_use_electron_fs

    inline function bindElectronPngjs():Void {

        if (!testedElectronPngjsAvailability) {
            testedElectronPngjsAvailability = true;
            try {
                electronRemote = js.Syntax.code("require('@electron/remote')");
                pngjs = js.Syntax.code("{0}.require('pngjs')", electronRemote);
            }
            catch (e:Dynamic) {}
        }

    }

    #end

    static var POT:Bool = true;

    function nearestPowerOfTwo(value:Int) {

        if (!POT) return value;

        value--;

        value |= value >> 1;
        value |= value >> 2;
        value |= value >> 4;
        value |= value >> 8;
        value |= value >> 16;

        value++;

        return value;

    }

}

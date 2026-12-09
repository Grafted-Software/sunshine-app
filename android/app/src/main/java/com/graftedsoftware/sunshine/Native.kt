package com.graftedsoftware.sunshine

/** The Rust library (`android/rust`): the Windows client's core plus the agent. Strings in, JSON out. */
object Native {
    init {
        // ONNX Runtime first, so the library finds it already loaded when the scanner opens it by name.
        System.loadLibrary("onnxruntime")
        System.loadLibrary("sunshine")
    }

    /** Loads the state and starts the sync thread; later calls do nothing. */
    @JvmStatic external fun start(dataDir: String, deviceName: String, os: String, androidId: String, tz: String)

    /** One request from the settings page: `{"status": n, "body": …}`. Blocks for network calls. */
    @JvmStatic external fun handle(method: String, path: String, body: String?): String

    /** Something the phone noticed, such as `foreground`. */
    @JvmStatic external fun event(name: String)

    /**
     * From the accessibility service: `on`, `off` (both block for the network), `screen-off`, `metered` (`1`/`0`) and
     * `plan` (`1` with Battery Saver on). Returns `{"scan": bool, "delayMs": n}`.
     */
    @JvmStatic external fun monitor(event: String, arg: String): String

    /**
     * One scan of a screenshot: RGBA_8888 rows in a direct buffer, or `null` when the screen can't be seen; `info` is the
     * window's title, app, address bar and text. Runs the models: call it off the main thread.
     * Returns `{"warn": null|false|true, "review": bool, "scan": bool, "delayMs": n}`.
     */
    @JvmStatic external fun scan(pixels: java.nio.ByteBuffer?, width: Int, height: Int, rowStride: Int, info: String): String
}

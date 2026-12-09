package com.graftedsoftware.sunshine

/** The Rust library (`android/rust`): the Windows client's core plus the agent. Strings in, JSON out. */
object Native {
    init {
        System.loadLibrary("sunshine")
    }

    /** Loads the state and starts the sync thread; later calls do nothing. */
    @JvmStatic external fun start(dataDir: String, deviceName: String, os: String, androidId: String, tz: String)

    /** One request from the settings page: `{"status": n, "body": …}`. Blocks for network calls. */
    @JvmStatic external fun handle(method: String, path: String, body: String?): String

    /** Something the phone noticed, such as `foreground`. */
    @JvmStatic external fun event(name: String)
}

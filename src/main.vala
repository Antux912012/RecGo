public static int main (string[] args) {
    // Ignore SIGPIPE so broken PipeWire/GStreamer IPC sockets never force-quit the app
    Posix.signal (Posix.Signal.PIPE, Posix.SIG_IGN);

    Gst.init (ref args);

    for (int i = 1; i < args.length; i++) {
        if (args[i] == "--mcp") {
            return RecGo.McpServer.run_stdio ();
        }
    }

    Adw.init ();

    var app = new RecGo.Application ();
    return app.run (args);
}

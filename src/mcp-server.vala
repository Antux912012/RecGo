using GLib;
using Json;

namespace RecGo {

    /**
     * Built-in Model Context Protocol (MCP) server over stdio (JSON-RPC 2.0).
     * Launch with `recgo --mcp` for headless AI video probing, silence detection,
     * frame extraction, multi-segment NLE trimming/concat, and preset export.
     */
    public class McpServer : GLib.Object {

        public static int run_stdio () {
            var stdin_stream = new DataInputStream (new UnixInputStream (0, false));
            stdin_stream.set_newline_type (DataStreamNewlineType.ANY);

            while (true) {
                string? line = null;
                try {
                    line = stdin_stream.read_line (null);
                } catch (GLib.Error e) {
                    break;
                }
                if (line == null) {
                    break;
                }
                string trimmed = line.strip ();
                if (trimmed.length == 0) {
                    continue;
                }

                string? response = handle_message (trimmed);
                if (response != null) {
                    stdout.printf ("%s\n", response);
                    stdout.flush ();
                }
            }
            return 0;
        }

        private static string? handle_message (string json_line) {
            var parser = new Json.Parser ();
            try {
                parser.load_from_data (json_line, -1);
            } catch (GLib.Error e) {
                return build_error_response (null, -32700, "Parse error: %s".printf (e.message));
            }

            var root = parser.get_root ();
            if (root == null || root.get_node_type () != Json.NodeType.OBJECT) {
                return build_error_response (null, -32600, "Invalid JSON-RPC request");
            }

            var obj = root.get_object ();
            Json.Node? id_node = obj.has_member ("id") ? obj.get_member ("id") : null;
            string method = obj.has_member ("method") ? obj.get_string_member ("method") : "";
            Json.Object? params_obj = (obj.has_member ("params") && obj.get_member ("params").get_node_type () == Json.NodeType.OBJECT)
                ? obj.get_object_member ("params")
                : null;

            if (method == "notifications/initialized" || method.has_prefix ("notifications/")) {
                return null;
            }

            if (method == "initialize") {
                var res = new Json.Object ();
                res.set_string_member ("protocolVersion", "2024-11-05");
                var caps = new Json.Object ();
                caps.set_object_member ("tools", new Json.Object ());
                res.set_object_member ("capabilities", caps);

                var info = new Json.Object ();
                info.set_string_member ("name", "recgo-mcp");
                info.set_string_member ("version", Config.VERSION);
                res.set_object_member ("serverInfo", info);
                return build_result_response (id_node, res);
            }

            if (method == "ping") {
                return build_result_response (id_node, new Json.Object ());
            }

            if (method == "tools/list") {
                var res = new Json.Object ();
                res.set_array_member ("tools", build_tools_list ());
                return build_result_response (id_node, res);
            }

            if (method == "tools/call") {
                if (params_obj == null || !params_obj.has_member ("name")) {
                    return build_error_response (id_node, -32602, "Missing tool name");
                }
                string tool_name = params_obj.get_string_member ("name");
                Json.Object? args = (params_obj.has_member ("arguments") && params_obj.get_member ("arguments").get_node_type () == Json.NodeType.OBJECT)
                    ? params_obj.get_object_member ("arguments")
                    : new Json.Object ();

                return dispatch_tool (id_node, tool_name, args);
            }

            return build_error_response (id_node, -32601, "Method not found: %s".printf (method));
        }

        private static Json.Array build_tools_list () {
            var arr = new Json.Array ();
            arr.add_object_element (make_tool_def (
                "recgo_sysinfo",
                "Report RecGo version, FFmpeg/ffprobe availability, hardware video encoders, capture devices, and export presets.",
                new string[] {}
            ));
            arr.add_object_element (make_tool_def (
                "recgo_list_recordings",
                "List video files in the user's Videos directory (or a given directory) sorted newest-first.",
                new string[] { "directory:string:Optional directory path (defaults to XDG Videos)" }
            ));
            arr.add_object_element (make_tool_def (
                "recgo_probe_media",
                "Inspect a video/audio file using ffprobe (duration, resolution, FPS, codecs, has_audio, has_video).",
                new string[] { "path:string:Absolute path to media file*" }
            ));
            arr.add_object_element (make_tool_def (
                "recgo_detect_silence",
                "Detect silent intervals in a media file and return suggested non-silent EditSegment ranges.",
                new string[] {
                    "path:string:Absolute path to media file*",
                    "noise_db:number:Silence threshold in dB (default -35)",
                    "min_duration_s:number:Minimum silence duration in seconds (default 0.8)"
                }
            ));
            arr.add_object_element (make_tool_def (
                "recgo_trim_export",
                "Trim and concatenate segments from a video/audio file using RecGo's FFmpeg pipeline (supports stream_copy, h264_mp4, prores_mov, archival_ffv1, gif_webp, audio_only).",
                new string[] {
                    "input_path:string:Input media file*",
                    "output_path:string:Optional output file path (auto-generated in Videos if omitted)",
                    "segments:array:Array of {start_ms, end_ms} objects*",
                    "preset:string:Export preset (stream_copy|h264_mp4|prores_mov|archival_ffv1|gif_webp|audio_only|vertical_9_16)",
                    "normalize_audio:boolean:Apply EBU R128 -16 LUFS loudnorm",
                    "reduce_noise:boolean:Apply highpass=80 + afftdn noise reduction"
                }
            ));
            arr.add_object_element (make_tool_def (
                "recgo_extract_frame",
                "Extract a single PNG or JPEG frame from a video at timestamp_ms for visual inspection.",
                new string[] {
                    "input_path:string:Input video file*",
                    "timestamp_ms:integer:Timestamp in milliseconds*",
                    "output_path:string:Optional output image path (defaults to /tmp)"
                }
            ));
            arr.add_object_element (make_tool_def (
                "recgo_concat_clips",
                "Concatenate multiple video files in order into a single MP4 output.",
                new string[] {
                    "input_paths:array:Ordered array of input video paths*",
                    "output_path:string:Output MP4 file path*"
                }
            ));
            return arr;
        }

        private static Json.Object make_tool_def (string name, string desc, string[] props_spec) {
            var tool = new Json.Object ();
            tool.set_string_member ("name", name);
            tool.set_string_member ("description", desc);

            var schema = new Json.Object ();
            schema.set_string_member ("type", "object");
            var props = new Json.Object ();
            var req = new Json.Array ();

            foreach (string spec in props_spec) {
                string[] parts = spec.split (":", 3);
                if (parts.length < 3) continue;
                string pname = parts[0];
                string ptype = parts[1];
                string pdesc = parts[2];
                bool is_req = pdesc.has_suffix ("*");
                if (is_req) {
                    pdesc = pdesc.substring (0, pdesc.length - 1);
                }
                var p = new Json.Object ();
                p.set_string_member ("type", ptype);
                p.set_string_member ("description", pdesc);
                props.set_object_member (pname, p);
                if (is_req) {
                    req.add_string_element (pname);
                }
            }

            schema.set_object_member ("properties", props);
            if (req.get_length () > 0) {
                schema.set_array_member ("required", req);
            }
            tool.set_object_member ("inputSchema", schema);
            return tool;
        }

        private static string dispatch_tool (Json.Node? id_node, string name, Json.Object args) {
            try {
                string text;
                switch (name) {
                case "recgo_sysinfo":
                    text = tool_sysinfo ();
                    break;
                case "recgo_list_recordings":
                    string? dir = args.has_member ("directory") ? args.get_string_member ("directory") : null;
                    text = tool_list_recordings (dir);
                    break;
                case "recgo_probe_media":
                    text = tool_probe_media (require_string (args, "path"));
                    break;
                case "recgo_detect_silence":
                    double noise_db = args.has_member ("noise_db") ? args.get_double_member ("noise_db") : -35.0;
                    double min_dur = args.has_member ("min_duration_s") ? args.get_double_member ("min_duration_s") : 0.8;
                    text = tool_detect_silence (require_string (args, "path"), noise_db, min_dur);
                    break;
                case "recgo_trim_export":
                    text = tool_trim_export (args);
                    break;
                case "recgo_extract_frame":
                    text = tool_extract_frame (args);
                    break;
                case "recgo_concat_clips":
                    text = tool_concat_clips (args);
                    break;
                default:
                    return build_error_response (id_node, -32601, "Unknown tool: %s".printf (name));
                }
                return build_tool_ok (id_node, text);
            } catch (GLib.Error e) {
                return build_tool_err (id_node, e.message);
            }
        }

        private static string require_string (Json.Object args, string key) throws GLib.Error {
            if (!args.has_member (key)) {
                throw new GLib.IOError.INVALID_ARGUMENT ("Missing required argument '%s'", key);
            }
            string val = args.get_string_member (key);
            if (val.strip () == "") {
                throw new GLib.IOError.INVALID_ARGUMENT ("Argument '%s' must not be empty", key);
            }
            return val;
        }

        private static string tool_sysinfo () {
            var root = new Json.Object ();
            root.set_string_member ("version", Config.VERSION);
            root.set_boolean_member ("ffmpeg_available", Gst.ffmpeg_available ());

            var codecs_arr = new Json.Array ();
            var codecs = Gst.get_supported_codecs ();
            for (uint i = 0; i < codecs.length; i++) {
                unowned Gst.CodecInfo c = codecs.get (i);
                var co = new Json.Object ();
                co.set_string_member ("id", c.id);
                co.set_string_member ("display_name", c.display_name);
                co.set_string_member ("element", c.element_name);
                co.set_boolean_member ("is_hardware", c.is_hardware);
                codecs_arr.add_object_element (co);
            }
            root.set_array_member ("codecs", codecs_arr);

            var dev_mgr = new Gst.DeviceManager ();
            var vdevs = new Json.Array ();
            var vlist = dev_mgr.get_cameras ();
            for (uint i = 0; i < vlist.length; i++) {
                vdevs.add_string_element (vlist.get (i).display_name);
            }
            root.set_array_member ("video_devices", vdevs);

            var adevs = new Json.Array ();
            var alist = dev_mgr.get_microphones ();
            for (uint i = 0; i < alist.length; i++) {
                adevs.add_string_element (alist.get (i).display_name);
            }
            root.set_array_member ("audio_devices", adevs);

            return node_to_json (make_obj_node (root));
        }

        private static string tool_list_recordings (string? dir_arg) throws GLib.Error {
            string dir_path = (dir_arg != null && dir_arg.strip () != "")
                ? dir_arg
                : (GLib.Environment.get_user_special_dir (GLib.UserDirectory.VIDEOS) ?? GLib.Path.build_filename (GLib.Environment.get_home_dir (), "Videos"));

            if (!GLib.FileUtils.test (dir_path, GLib.FileTest.IS_DIR)) {
                throw new GLib.IOError.NOT_FOUND ("Directory not found: %s", dir_path);
            }

            var items = new GLib.GenericArray<Json.Object> ();
            var d = GLib.Dir.open (dir_path, 0);
            string? name = null;
            while ((name = d.read_name ()) != null) {
                string low = name.down ();
                if (!(low.has_suffix (".mp4") || low.has_suffix (".mkv") || low.has_suffix (".mov") ||
                      low.has_suffix (".webm") || low.has_suffix (".webp") || low.has_suffix (".m4a"))) {
                    continue;
                }
                string full = GLib.Path.build_filename (dir_path, name);
                var f = GLib.File.new_for_path (full);
                var info = f.query_info ("standard::size,time::modified", GLib.FileQueryInfoFlags.NONE);
                var o = new Json.Object ();
                o.set_string_member ("name", name);
                o.set_string_member ("path", full);
                o.set_int_member ("size_bytes", info.get_size ());
                var dt = info.get_modification_date_time ();
                o.set_string_member ("modified", dt != null ? (dt.format_iso8601 () ?? "") : "");
                items.add (o);
            }

            items.sort ((a, b) => {
                return strcmp (b.get_string_member ("modified"), a.get_string_member ("modified"));
            });

            var arr = new Json.Array ();
            for (uint i = 0; i < items.length; i++) {
                arr.add_object_element (items.get (i));
            }
            var res = new Json.Object ();
            res.set_string_member ("directory", dir_path);
            res.set_array_member ("files", arr);
            return node_to_json (make_obj_node (res));
        }

        private static string tool_probe_media (string path) throws GLib.Error {
            if (!GLib.FileUtils.test (path, GLib.FileTest.IS_REGULAR)) {
                throw new GLib.IOError.NOT_FOUND ("File not found: %s", path);
            }
            string? ffprobe = GLib.Environment.find_program_in_path ("ffprobe");
            if (ffprobe == null) {
                throw new GLib.IOError.NOT_FOUND ("ffprobe is not installed in PATH");
            }
            string[] argv = { ffprobe, "-v", "quiet", "-print_format", "json", "-show_format", "-show_streams", path, null };
            var sub = new GLib.Subprocess.newv (argv, GLib.SubprocessFlags.STDOUT_PIPE | GLib.SubprocessFlags.STDERR_PIPE);
            string out_s, err_s;
            sub.communicate_utf8 (null, null, out out_s, out err_s);
            if (!sub.get_successful ()) {
                throw new GLib.IOError.FAILED ("ffprobe failed: %s", err_s.strip ());
            }
            return out_s.strip ();
        }

        private static string tool_detect_silence (string path, double noise_db, double min_dur) throws GLib.Error {
            if (!GLib.FileUtils.test (path, GLib.FileTest.IS_REGULAR)) {
                throw new GLib.IOError.NOT_FOUND ("File not found: %s", path);
            }
            string? ffmpeg = GLib.Environment.find_program_in_path ("ffmpeg");
            if (ffmpeg == null) {
                throw new GLib.IOError.NOT_FOUND ("ffmpeg is not installed in PATH");
            }

            /* Query total duration first via ffprobe */
            double total_dur_s = 0.0;
            string probe_json = tool_probe_media (path);
            var p = new Json.Parser ();
            p.load_from_data (probe_json, -1);
            if (p.get_root () != null && p.get_root ().get_node_type () == Json.NodeType.OBJECT) {
                var prob_obj = p.get_root ().get_object ();
                if (prob_obj.has_member ("format") && prob_obj.get_member ("format").get_node_type () == Json.NodeType.OBJECT) {
                    var fmt = prob_obj.get_object_member ("format");
                    if (fmt.has_member ("duration") && fmt.get_member ("duration").get_node_type () == Json.NodeType.VALUE) {
                        total_dur_s = double.parse (fmt.get_string_member ("duration"));
                    }
                }
            }

            string af = "silencedetect=noise=%sdB:d=%s".printf (
                noise_db.to_string (),
                min_dur.to_string ());
            string[] argv = { ffmpeg, "-hide_banner", "-i", path, "-af", af, "-f", "null", "-", null };
            var sub = new GLib.Subprocess.newv (argv, GLib.SubprocessFlags.STDERR_PIPE);
            string out_s, err_s;
            sub.communicate_utf8 (null, null, out out_s, out err_s);
            if (!sub.get_successful ()) {
                throw new GLib.IOError.FAILED ("ffmpeg silencedetect failed: %s", err_s.strip ());
            }

            var silences = new Json.Array ();
            var keep_segs = new Json.Array ();
            double cur_keep_start = 0.0;
            double pending_start = -1.0;

            foreach (string line in err_s.split ("\n")) {
                int idx_s = line.index_of ("silence_start:");
                if (idx_s >= 0) {
                    double s = double.parse (line.substring (idx_s + 14).strip ());
                    pending_start = s;
                    if (s > cur_keep_start + 0.05) {
                        var seg = new Json.Object ();
                        seg.set_int_member ("start_ms", (int64) (cur_keep_start * 1000.0));
                        seg.set_int_member ("end_ms", (int64) (s * 1000.0));
                        keep_segs.add_object_element (seg);
                    }
                }
                int idx_e = line.index_of ("silence_end:");
                if (idx_e >= 0) {
                    string rest = line.substring (idx_e + 12).strip ();
                    string[] toks = rest.split (" ");
                    double e = double.parse (toks[0]);
                    var si = new Json.Object ();
                    si.set_double_member ("start_s", pending_start >= 0 ? pending_start : 0.0);
                    si.set_double_member ("end_s", e);
                    silences.add_object_element (si);
                    cur_keep_start = e;
                    pending_start = -1.0;
                }
            }

            if (total_dur_s > cur_keep_start + 0.05) {
                var seg = new Json.Object ();
                seg.set_int_member ("start_ms", (int64) (cur_keep_start * 1000.0));
                seg.set_int_member ("end_ms", (int64) (total_dur_s * 1000.0));
                keep_segs.add_object_element (seg);
            }

            var res = new Json.Object ();
            res.set_double_member ("duration_s", total_dur_s);
            res.set_array_member ("silences", silences);
            res.set_array_member ("suggested_keep_segments", keep_segs);
            return node_to_json (make_obj_node (res));
        }

        private static Gst.ExportPreset parse_preset (string? s) {
            if (s == null) return Gst.ExportPreset.H264_MP4;
            switch (s.down ()) {
            case "stream_copy": return Gst.ExportPreset.STREAM_COPY;
            case "prores_mov": return Gst.ExportPreset.PRORES_MOV;
            case "archival_ffv1": return Gst.ExportPreset.ARCHIVAL_FFV1;
            case "gif_webp": return Gst.ExportPreset.GIF_WEBP;
            case "audio_only": return Gst.ExportPreset.AUDIO_ONLY;
            case "vertical_9_16": return Gst.ExportPreset.VERTICAL_9_16;
            case "h264_mp4":
            default:
                return Gst.ExportPreset.H264_MP4;
            }
        }

        private static string tool_trim_export (Json.Object args) throws GLib.Error {
            string input_path = require_string (args, "input_path");
            if (!args.has_member ("segments") || args.get_member ("segments").get_node_type () != Json.NodeType.ARRAY) {
                throw new GLib.IOError.INVALID_ARGUMENT ("Missing 'segments' array");
            }
            var seg_arr = args.get_array_member ("segments");
            if (seg_arr.get_length () == 0) {
                throw new GLib.IOError.INVALID_ARGUMENT ("'segments' array must not be empty");
            }

            var segs = new Gst.EditSegment[seg_arr.get_length ()];
            for (uint i = 0; i < seg_arr.get_length (); i++) {
                if (seg_arr.get_element (i).get_node_type () != Json.NodeType.OBJECT) {
                    throw new GLib.IOError.INVALID_ARGUMENT ("Each segment must be an object");
                }
                var so = seg_arr.get_object_element (i);
                if (!so.has_member ("start_ms") || !so.has_member ("end_ms")) {
                    throw new GLib.IOError.INVALID_ARGUMENT ("Segment missing start_ms or end_ms");
                }
                segs[i] = {
                    (uint64) so.get_int_member ("start_ms"),
                    (uint64) so.get_int_member ("end_ms")
                };
            }

            string? preset_str = args.has_member ("preset") ? args.get_string_member ("preset") : "h264_mp4";
            Gst.ExportPreset preset = parse_preset (preset_str);
            bool norm = args.has_member ("normalize_audio") ? args.get_boolean_member ("normalize_audio") : false;
            bool denoise = args.has_member ("reduce_noise") ? args.get_boolean_member ("reduce_noise") : false;

            string output_path;
            if (args.has_member ("output_path") && args.get_string_member ("output_path").strip () != "") {
                output_path = args.get_string_member ("output_path");
            } else {
                string videos = GLib.Environment.get_user_special_dir (GLib.UserDirectory.VIDEOS) ?? "/tmp";
                string ts = (new GLib.DateTime.now_local ()).format ("%Y-%m-%d_%H-%M-%S") ?? "mcp";
                output_path = GLib.Path.build_filename (videos, "RecGo-MCP-%s.%s".printf (ts, Gst.export_preset_extension (preset)));
            }

            Gst.FfmpegExportOptions opts = { preset, norm, denoise };
            Gst.ffmpeg_export_sync (input_path, output_path, segs, opts);

            var f = GLib.File.new_for_path (output_path);
            var info = f.query_info ("standard::size", GLib.FileQueryInfoFlags.NONE);
            var res = new Json.Object ();
            res.set_string_member ("output_path", output_path);
            res.set_int_member ("size_bytes", info.get_size ());
            res.set_int_member ("segment_count", segs.length);
            return node_to_json (make_obj_node (res));
        }

        private static string tool_extract_frame (Json.Object args) throws GLib.Error {
            string input_path = require_string (args, "input_path");
            if (!GLib.FileUtils.test (input_path, GLib.FileTest.IS_REGULAR)) {
                throw new GLib.IOError.NOT_FOUND ("Input file does not exist: %s", input_path);
            }
            int64 ts_ms = args.has_member ("timestamp_ms") ? args.get_int_member ("timestamp_ms") : 0;
            string out_path = (args.has_member ("output_path") && args.get_string_member ("output_path").strip () != "")
                ? args.get_string_member ("output_path")
                : GLib.Path.build_filename (GLib.Environment.get_user_cache_dir (), "recgo-frame-%lld.png".printf (ts_ms));

            string? ffmpeg = GLib.Environment.find_program_in_path ("ffmpeg");
            if (ffmpeg == null) {
                throw new GLib.IOError.NOT_FOUND ("ffmpeg is not installed in PATH");
            }
            string ss = ((double) int64.max (0, ts_ms) / 1000.0).to_string ();
            string[] argv = { ffmpeg, "-y", "-hide_banner", "-loglevel", "error", "-ss", ss, "-i", input_path, "-frames:v", "1", out_path, null };
            var sub = new GLib.Subprocess.newv (argv, GLib.SubprocessFlags.STDERR_PIPE);
            string out_s, err_s;
            sub.communicate_utf8 (null, null, out out_s, out err_s);
            if (!sub.get_successful ()) {
                throw new GLib.IOError.FAILED ("Frame extraction failed: %s", err_s.strip ());
            }
            var res = new Json.Object ();
            res.set_string_member ("output_path", out_path);
            res.set_int_member ("timestamp_ms", ts_ms);
            return node_to_json (make_obj_node (res));
        }

        private static string tool_concat_clips (Json.Object args) throws GLib.Error {
            if (!args.has_member ("input_paths") || args.get_member ("input_paths").get_node_type () != Json.NodeType.ARRAY) {
                throw new GLib.IOError.INVALID_ARGUMENT ("Missing 'input_paths' array");
            }
            string output_path = require_string (args, "output_path");
            var arr = args.get_array_member ("input_paths");
            if (arr.get_length () < 2) {
                throw new GLib.IOError.INVALID_ARGUMENT ("At least 2 clips are required");
            }

            string? ffmpeg = GLib.Environment.find_program_in_path ("ffmpeg");
            if (ffmpeg == null) {
                throw new GLib.IOError.NOT_FOUND ("ffmpeg is not installed in PATH");
            }

            string list_path;
            int tmp_fd = GLib.FileUtils.open_tmp ("recgo-concat-XXXXXX.txt", out list_path);
            if (tmp_fd >= 0) {
                Posix.close (tmp_fd);
            }
            var sb = new GLib.StringBuilder ();
            for (uint i = 0; i < arr.get_length (); i++) {
                string p = arr.get_string_element (i);
                if (p.contains ("\n") || p.contains ("\r")) {
                    GLib.FileUtils.unlink (list_path);
                    throw new GLib.IOError.INVALID_ARGUMENT ("Invalid newline in input path");
                }
                sb.append_printf ("file '%s'\n", p.replace ("'", "'\\''"));
            }
            GLib.FileUtils.set_contents (list_path, sb.str);

            try {
                string[] argv = { ffmpeg, "-y", "-hide_banner", "-loglevel", "error", "-f", "concat", "-safe", "0", "-i", list_path, "-c", "copy", output_path, null };
                var sub = new GLib.Subprocess.newv (argv, GLib.SubprocessFlags.STDERR_PIPE);
                string out_s, err_s;
                sub.communicate_utf8 (null, null, out out_s, out err_s);
                if (!sub.get_successful ()) {
                    throw new GLib.IOError.FAILED ("Concat failed: %s", err_s.strip ());
                }
            } finally {
                GLib.FileUtils.unlink (list_path);
            }

            var res = new Json.Object ();
            res.set_string_member ("output_path", output_path);
            res.set_int_member ("clip_count", (int64) arr.get_length ());
            return node_to_json (make_obj_node (res));
        }

        private static string build_tool_ok (Json.Node? id_node, string text) {
            var item = new Json.Object ();
            item.set_string_member ("type", "text");
            item.set_string_member ("text", text);
            var content = new Json.Array ();
            content.add_object_element (item);

            var res = new Json.Object ();
            res.set_array_member ("content", content);
            res.set_boolean_member ("isError", false);
            return build_result_response (id_node, res);
        }

        private static string build_tool_err (Json.Node? id_node, string err_msg) {
            var item = new Json.Object ();
            item.set_string_member ("type", "text");
            item.set_string_member ("text", err_msg);
            var content = new Json.Array ();
            content.add_object_element (item);

            var res = new Json.Object ();
            res.set_array_member ("content", content);
            res.set_boolean_member ("isError", true);
            return build_result_response (id_node, res);
        }

        private static string build_result_response (Json.Node? id_node, Json.Object result_obj) {
            var root = new Json.Object ();
            root.set_string_member ("jsonrpc", "2.0");
            if (id_node != null) {
                root.set_member ("id", id_node.copy ());
            } else {
                root.set_null_member ("id");
            }
            root.set_object_member ("result", result_obj);
            return node_to_json (make_obj_node (root));
        }

        private static string build_error_response (Json.Node? id_node, int code, string msg) {
            var err = new Json.Object ();
            err.set_int_member ("code", code);
            err.set_string_member ("message", msg);

            var root = new Json.Object ();
            root.set_string_member ("jsonrpc", "2.0");
            if (id_node != null) {
                root.set_member ("id", id_node.copy ());
            } else {
                root.set_null_member ("id");
            }
            root.set_object_member ("error", err);
            return node_to_json (make_obj_node (root));
        }

        private static Json.Node make_obj_node (Json.Object obj) {
            var node = new Json.Node (Json.NodeType.OBJECT);
            node.set_object (obj);
            return node;
        }

        private static string node_to_json (Json.Node node) {
            var gen = new Json.Generator ();
            gen.set_root (node);
            gen.set_pretty (false);
            return gen.to_data (null);
        }
    }
}

namespace RecGo {

    public class EditorView : Gtk.Box {
        public signal void toast_requested (string message);

        private SafeSettings settings;
        private Gtk.ListBox clip_list;
        private Gtk.Picture video_picture;
        private Gtk.MediaFile? media_file = null;
        private TimelineWidget timeline;

        private Gtk.Button btn_play_pause;
        private Gtk.Image play_icon;
        private Gtk.Label timecode_label;
        private Gtk.Label trim_label;
        private Gtk.DropDown preset_dropdown;
        private Gtk.CheckButton norm_check;
        private Gtk.CheckButton denoise_check;
        private Gtk.Button btn_export;
        private Gtk.Button btn_cancel_export;
        private Gtk.ProgressBar export_progress;

        private GLib.GenericArray<string> clip_paths = new GLib.GenericArray<string> ();
        private string? active_clip_path = null;
        private string? last_export_path = null;
        private Gst.Editor editor;
        private bool is_exporting = false;
        private bool guard_clip_select = false;
        private uint shuttle_timer_id = 0;
        private int shuttle_dir = 0; // -1 = reverse (J), 0 = stopped (K), 1 = forward (L)

        public EditorView (SafeSettings settings) {
            Object (orientation: Gtk.Orientation.VERTICAL, spacing: 0);
            this.settings = settings;
            this.editor = new Gst.Editor ();

            editor.progress.connect ((frac) => {
                export_progress.set_fraction (frac);
            });
            editor.finished.connect ((success, err_msg) => {
                is_exporting = false;
                btn_export.set_sensitive (active_clip_path != null);
                btn_cancel_export.set_visible (false);
                export_progress.set_visible (false);
                if (success) {
                    string name = (last_export_path != null) ? GLib.Path.get_basename (last_export_path) : "Videos folder";
                    toast_requested ("Exported: %s".printf (name));
                    if (last_export_path != null && GLib.FileUtils.test (last_export_path, GLib.FileTest.EXISTS)) {
                        add_and_select_clip (last_export_path);
                    }
                } else {
                    toast_requested (err_msg ?? "Export failed");
                }
            });

            build_ui ();
            setup_shortcuts ();
        }

        private void setup_shortcuts () {
            var key_ctrl = new Gtk.EventControllerKey ();
            key_ctrl.key_pressed.connect ((keyval, keycode, state) => {
                if (active_clip_path == null)
                    return false;

                bool ctrl = (state & Gdk.ModifierType.CONTROL_MASK) != 0;
                uint lower = Gdk.keyval_to_lower (keyval);

                if (lower == Gdk.Key.space) {
                    stop_shuttle ();
                    toggle_playback ();
                    return true;
                } else if (lower == Gdk.Key.j) {
                    start_reverse_shuttle ();
                    return true;
                } else if (lower == Gdk.Key.k) {
                    stop_shuttle ();
                    if (media_file != null)
                        media_file.pause ();
                    return true;
                } else if (lower == Gdk.Key.l) {
                    start_forward_shuttle ();
                    return true;
                } else if (lower == Gdk.Key.i) {
                    timeline.set_in_point_at_playhead ();
                    return true;
                } else if (lower == Gdk.Key.o) {
                    timeline.set_out_point_at_playhead ();
                    return true;
                } else if (lower == Gdk.Key.s || (ctrl && lower == Gdk.Key.b)) {
                    perform_split ();
                    return true;
                } else if (keyval == Gdk.Key.Delete || keyval == Gdk.Key.BackSpace) {
                    perform_ripple_delete ();
                    return true;
                } else if (ctrl && (state & Gdk.ModifierType.SHIFT_MASK) != 0 && lower == Gdk.Key.z) {
                    if (timeline.redo ()) {
                        update_timecode_labels ();
                        toast_requested ("Redo timeline edit");
                    }
                    return true;
                } else if (ctrl && lower == Gdk.Key.y) {
                    if (timeline.redo ()) {
                        update_timecode_labels ();
                        toast_requested ("Redo timeline edit");
                    }
                    return true;
                } else if (ctrl && lower == Gdk.Key.z) {
                    if (timeline.undo ()) {
                        update_timecode_labels ();
                        toast_requested ("Undo timeline edit");
                    }
                    return true;
                } else if (keyval == Gdk.Key.Left) {
                    bool shift = (state & Gdk.ModifierType.SHIFT_MASK) != 0;
                    step_ms (shift ? -1000 : -33);
                    return true;
                } else if (keyval == Gdk.Key.Right) {
                    bool shift = (state & Gdk.ModifierType.SHIFT_MASK) != 0;
                    step_ms (shift ? 1000 : 33);
                    return true;
                } else if (lower == Gdk.Key.m) {
                    timeline.add_marker_at_playhead ();
                    toast_requested ("Marker M%u added".printf (timeline.get_marker_count ()));
                    return true;
                }
                return false;
            });
            add_controller (key_ctrl);
        }

        private void stop_shuttle () {
            shuttle_dir = 0;
            if (shuttle_timer_id != 0) {
                GLib.Source.remove (shuttle_timer_id);
                shuttle_timer_id = 0;
            }
        }

        private void start_reverse_shuttle () {
            if (media_file == null || timeline.duration_ms <= 0)
                return;
            media_file.pause ();
            if (shuttle_dir == -1 && shuttle_timer_id != 0)
                return;
            stop_shuttle ();
            shuttle_dir = -1;
            shuttle_timer_id = GLib.Timeout.add (100, () => {
                if (media_file == null || shuttle_dir != -1) {
                    shuttle_timer_id = 0;
                    return false;
                }
                int64 target = int64.max (0, timeline.position_ms - 250);
                media_file.seek (target * 1000);
                timeline.update_position_ms (target);
                update_timecode_labels ();
                if (target <= 0) {
                    stop_shuttle ();
                    return false;
                }
                return true;
            });
        }

        private void start_forward_shuttle () {
            if (media_file == null || timeline.duration_ms <= 0)
                return;
            if (shuttle_dir == 1 && media_file.get_playing ()) {
                // Step +2s on repeated L press
                step_seconds (2);
                return;
            }
            stop_shuttle ();
            shuttle_dir = 1;
            media_file.play ();
        }

        private void perform_split () {
            if (timeline.add_split_at_playhead ()) {
                update_timecode_labels ();
                toast_requested ("Split added (%u segments)".printf (timeline.get_active_segment_count ()));
            } else {
                toast_requested ("Move playhead inside a segment to split");
            }
        }

        private void perform_ripple_delete () {
            if (timeline.ripple_delete_at_playhead ()) {
                update_timecode_labels ();
                toast_requested ("Ripple deleted segment (%u remaining)".printf (timeline.get_active_segment_count ()));
            } else {
                toast_requested ("Split clip first before ripple-deleting a segment");
            }
        }

        private void build_ui () {
            var top_split = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            top_split.set_vexpand (true);

            // Left: Project Bin (Kdenlive-inspired)
            var bin_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            bin_box.set_size_request (220, -1);
            bin_box.set_margin_top (10);
            bin_box.set_margin_bottom (10);
            bin_box.set_margin_start (10);
            bin_box.set_margin_end (10);

            var bin_header = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            var bin_title = new Gtk.Label ("Project Bin");
            bin_title.add_css_class ("heading");
            bin_title.set_xalign (0.0f);
            bin_title.set_hexpand (true);
            var add_btn = new Gtk.Button.from_icon_name ("list-add-symbolic");
            add_btn.set_tooltip_text ("Add Video Clip");
            add_btn.clicked.connect (() => open_file_picker ());
            bin_header.append (bin_title);
            bin_header.append (add_btn);
            bin_box.append (bin_header);

            clip_list = new Gtk.ListBox ();
            clip_list.add_css_class ("boxed-list");
            clip_list.set_selection_mode (Gtk.SelectionMode.SINGLE);
            clip_list.row_selected.connect ((row) => {
                if (guard_clip_select) return;
                if (row != null) {
                    int idx = row.get_index ();
                    if (idx >= 0 && (uint) idx < clip_paths.length) {
                        load_clip (clip_paths.get ((uint) idx));
                    }
                }
            });
            this.destroy.connect (() => {
                stop_shuttle ();
            });

            var bin_scroll = new Gtk.ScrolledWindow ();
            bin_scroll.set_vexpand (true);
            bin_scroll.set_child (clip_list);
            bin_box.append (bin_scroll);

            top_split.append (bin_box);
            top_split.append (new Gtk.Separator (Gtk.Orientation.VERTICAL));

            // Right: Monitor + Transport + Deliver Bar
            var monitor_box = new Gtk.Box (Gtk.Orientation.VERTICAL, 8);
            monitor_box.set_hexpand (true);
            monitor_box.set_vexpand (true);
            monitor_box.set_margin_top (10);
            monitor_box.set_margin_bottom (8);
            monitor_box.set_margin_start (10);
            monitor_box.set_margin_end (10);

            video_picture = new Gtk.Picture ();
            video_picture.set_hexpand (true);
            video_picture.set_vexpand (true);
            video_picture.set_content_fit (Gtk.ContentFit.CONTAIN);
            monitor_box.append (video_picture);

            // Row 1: NLE Transport & Cut Tools
            var transport = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 6);
            transport.set_halign (Gtk.Align.FILL);

            btn_play_pause = new Gtk.Button ();
            play_icon = new Gtk.Image.from_icon_name ("media-playback-start-symbolic");
            btn_play_pause.set_child (play_icon);
            btn_play_pause.set_tooltip_text ("Play / Pause (Space / J-K-L)");
            btn_play_pause.set_sensitive (false);
            btn_play_pause.clicked.connect (() => {
                stop_shuttle ();
                toggle_playback ();
            });
            transport.append (btn_play_pause);

            var back_btn = new Gtk.Button.with_label ("-1s");
            back_btn.set_tooltip_text ("Step back 1 second (J = reverse shuttle)");
            back_btn.clicked.connect (() => step_seconds (-1));
            transport.append (back_btn);

            var fwd_btn = new Gtk.Button.with_label ("+1s");
            fwd_btn.set_tooltip_text ("Step forward 1 second (L = forward shuttle)");
            fwd_btn.clicked.connect (() => step_seconds (1));
            transport.append (fwd_btn);

            transport.append (new Gtk.Separator (Gtk.Orientation.VERTICAL));

            var in_btn = new Gtk.Button.with_label ("In (I)");
            in_btn.set_tooltip_text ("Trim Start to Playhead (I)");
            in_btn.clicked.connect (() => timeline.set_in_point_at_playhead ());
            transport.append (in_btn);

            var out_btn = new Gtk.Button.with_label ("Out (O)");
            out_btn.set_tooltip_text ("Trim End to Playhead (O)");
            out_btn.clicked.connect (() => timeline.set_out_point_at_playhead ());
            transport.append (out_btn);

            var split_btn = new Gtk.Button.with_label ("Split (S)");
            split_btn.set_tooltip_text ("Razor Split at Playhead (S / Ctrl+B)");
            split_btn.clicked.connect (() => perform_split ());
            transport.append (split_btn);

            var ripple_btn = new Gtk.Button.with_label ("Ripple Del");
            ripple_btn.set_tooltip_text ("Ripple Delete Segment at Playhead (Del)");
            ripple_btn.clicked.connect (() => perform_ripple_delete ());
            transport.append (ripple_btn);

            var mark_btn = new Gtk.Button.with_label ("Mark (M)");
            mark_btn.set_tooltip_text ("Add Timeline Marker at Playhead (M)");
            mark_btn.clicked.connect (() => {
                timeline.add_marker_at_playhead ();
                toast_requested ("Marker M%u added".printf (timeline.get_marker_count ()));
            });
            transport.append (mark_btn);

            var reset_btn = new Gtk.Button.with_label ("Reset");
            reset_btn.set_tooltip_text ("Reset Trim & Splits");
            reset_btn.clicked.connect (() => timeline.reset_trim ());
            transport.append (reset_btn);

            timecode_label = new Gtk.Label ("00:00 / 00:00");
            timecode_label.add_css_class ("numeric");
            timecode_label.add_css_class ("dim-label");
            timecode_label.set_hexpand (true);
            timecode_label.set_xalign (1.0f);
            transport.append (timecode_label);

            trim_label = new Gtk.Label ("");
            trim_label.add_css_class ("numeric");
            trim_label.add_css_class ("dim-label");
            transport.append (trim_label);

            monitor_box.append (transport);

            // Row 2: Deliver Preset + Audio Post-Processing + Export / Cancel
            var deliver_bar = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            deliver_bar.set_halign (Gtk.Align.FILL);

            var preset_lbl = new Gtk.Label ("Deliver:");
            preset_lbl.add_css_class ("dim-label");
            deliver_bar.append (preset_lbl);

            preset_dropdown = new Gtk.DropDown.from_strings ({
                Gst.export_preset_label (Gst.ExportPreset.STREAM_COPY),
                Gst.export_preset_label (Gst.ExportPreset.H264_MP4),
                Gst.export_preset_label (Gst.ExportPreset.PRORES_MOV),
                Gst.export_preset_label (Gst.ExportPreset.ARCHIVAL_FFV1),
                Gst.export_preset_label (Gst.ExportPreset.GIF_WEBP),
                Gst.export_preset_label (Gst.ExportPreset.AUDIO_ONLY),
                Gst.export_preset_label (Gst.ExportPreset.VERTICAL_9_16)
            });
            preset_dropdown.set_selected (1); // Default: Web / H.264 (MP4)
            preset_dropdown.set_tooltip_text ("FFmpeg Deliver Export Preset");
            deliver_bar.append (preset_dropdown);

            norm_check = new Gtk.CheckButton.with_label ("Normalize (-16 LUFS)");
            norm_check.set_tooltip_text ("Apply EBU R128 loudness normalization (-16 LUFS)");
            deliver_bar.append (norm_check);

            denoise_check = new Gtk.CheckButton.with_label ("Reduce Noise");
            denoise_check.set_tooltip_text ("Apply background noise reduction (highpass + FFT denoise)");
            deliver_bar.append (denoise_check);

            var spacer = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 0);
            spacer.set_hexpand (true);
            deliver_bar.append (spacer);

            btn_cancel_export = new Gtk.Button.with_label ("Cancel Export");
            btn_cancel_export.add_css_class ("destructive-action");
            btn_cancel_export.add_css_class ("pill");
            btn_cancel_export.set_visible (false);
            btn_cancel_export.clicked.connect (() => {
                editor.cancel ();
            });
            deliver_bar.append (btn_cancel_export);

            btn_export = new Gtk.Button.with_label ("Export");
            btn_export.add_css_class ("suggested-action");
            btn_export.add_css_class ("pill");
            btn_export.set_sensitive (false);
            btn_export.clicked.connect (() => start_export ());
            deliver_bar.append (btn_export);

            monitor_box.append (deliver_bar);

            export_progress = new Gtk.ProgressBar ();
            export_progress.set_visible (false);
            export_progress.set_show_text (true);
            monitor_box.append (export_progress);

            top_split.append (monitor_box);
            append (top_split);
            append (new Gtk.Separator (Gtk.Orientation.HORIZONTAL));

            // Bottom: Multi-segment V1/A1 Timeline
            timeline = new TimelineWidget ();
            timeline.seek_requested.connect ((pos_ms) => {
                if (media_file != null) {
                    media_file.seek (pos_ms * 1000);
                }
                update_timecode_labels ();
            });
            timeline.range_changed.connect ((in_ms, out_ms) => {
                update_timecode_labels ();
            });
            timeline.segments_changed.connect (() => {
                update_timecode_labels ();
            });
            append (timeline);
        }

        public void add_and_select_clip (string path, int64[]? marker_ms = null) {
            if (path == "") return;
            int found = -1;
            for (uint i = 0; i < clip_paths.length; i++) {
                if (clip_paths.get (i) == path) {
                    found = (int) i;
                    break;
                }
            }
            if (found < 0) {
                clip_paths.add (path);
                var row = new Adw.ActionRow ();
                row.set_title (GLib.Path.get_basename (path));
                row.set_subtitle (GLib.Path.get_dirname (path));
                clip_list.append (row);
                found = (int) clip_paths.length - 1;
            }
            var row = clip_list.get_row_at_index (found);
            if (row != null) {
                guard_clip_select = true;
                clip_list.select_row (row);
                guard_clip_select = false;
            }
            load_clip (path, marker_ms);
        }

        private void load_clip (string path, int64[]? initial_markers = null) {
            stop_shuttle ();
            active_clip_path = path;
            if (media_file != null) {
                media_file.pause ();
            }
            media_file = Gtk.MediaFile.for_filename (path);
            video_picture.set_paintable (media_file);
            btn_play_pause.set_sensitive (true);
            btn_export.set_sensitive (!is_exporting);

            bool duration_loaded = false;
            media_file.notify["duration"].connect (() => {
                if (duration_loaded) return;
                int64 dur_us = media_file.get_duration ();
                if (dur_us > 0) {
                    duration_loaded = true;
                    timeline.load_duration_ms (dur_us / 1000);
                    if (initial_markers != null) {
                        for (int i = 0; i < initial_markers.length; i++) {
                            timeline.add_marker_at_ms (initial_markers[i], "C%d".printf (i + 1));
                        }
                    }
                    update_timecode_labels ();
                }
            });
            media_file.notify["timestamp"].connect (() => {
                int64 pos_us = media_file.get_timestamp ();
                timeline.update_position_ms (pos_us / 1000);
                update_timecode_labels ();
            });
            media_file.notify["playing"].connect (() => {
                play_icon.set_from_icon_name (
                    media_file.get_playing () ? "media-playback-pause-symbolic" : "media-playback-start-symbolic"
                );
            });
        }

        private void toggle_playback () {
            if (media_file == null) return;
            if (media_file.get_playing ()) {
                media_file.pause ();
            } else {
                media_file.play ();
            }
        }

        private void step_ms (int64 delta_ms) {
            if (media_file == null || timeline.duration_ms <= 0) return;
            int64 target = (timeline.position_ms + delta_ms).clamp (0, timeline.duration_ms);
            media_file.seek (target * 1000);
            timeline.update_position_ms (target);
            update_timecode_labels ();
        }

        private void step_seconds (int delta_s) {
            step_ms ((int64) delta_s * 1000);
        }

        private static string fmt_ms (int64 ms) {
            int64 clamped = int64.max (0, ms);
            int total_s = (int) (clamped / 1000);
            int frac_ms = (int) (clamped % 1000);
            return "%02d:%02d.%03d".printf (total_s / 60, total_s % 60, frac_ms);
        }

        private void update_timecode_labels () {
            timecode_label.set_text ("%s / %s".printf (fmt_ms (timeline.position_ms), fmt_ms (timeline.duration_ms)));
            if (timeline.duration_ms > 0) {
                uint n_segs = timeline.get_active_segment_count ();
                if (n_segs > 1) {
                    trim_label.set_text ("[%s – %s | %u segs]".printf (
                        fmt_ms (timeline.in_point_ms), fmt_ms (timeline.out_point_ms), n_segs));
                } else {
                    trim_label.set_text ("[%s – %s]".printf (
                        fmt_ms (timeline.in_point_ms), fmt_ms (timeline.out_point_ms)));
                }
            } else {
                trim_label.set_text ("");
            }
        }

        private void open_file_picker () {
            var dialog = new Gtk.FileDialog ();
            dialog.set_title ("Open Video Clip");
            var filter = new Gtk.FileFilter ();
            filter.name = "Video files";
            filter.add_mime_type ("video/*");
            var filters = new GLib.ListStore (typeof (Gtk.FileFilter));
            filters.append (filter);
            dialog.set_filters (filters);

            var win = get_root () as Gtk.Window;
            dialog.open.begin (win, null, (obj, res) => {
                try {
                    var file = dialog.open.end (res);
                    if (file != null && file.get_path () != null) {
                        add_and_select_clip (file.get_path ());
                    }
                } catch (GLib.Error e) {
                    // Cancelled
                }
            });
        }

        private Gst.ExportPreset selected_preset () {
            uint sel = preset_dropdown.get_selected ();
            switch (sel) {
            case 0: return Gst.ExportPreset.STREAM_COPY;
            case 2: return Gst.ExportPreset.PRORES_MOV;
            case 3: return Gst.ExportPreset.ARCHIVAL_FFV1;
            case 4: return Gst.ExportPreset.GIF_WEBP;
            case 5: return Gst.ExportPreset.AUDIO_ONLY;
            case 6: return Gst.ExportPreset.VERTICAL_9_16;
            case 1:
            default:
                return Gst.ExportPreset.H264_MP4;
            }
        }

        private void start_export () {
            if (active_clip_path == null || is_exporting)
                return;

            var codecs = Gst.get_supported_codecs ();
            Gst.VideoCodec codec = Gst.VideoCodec.H264;
            Gst.ContainerFormat container = Gst.ContainerFormat.MP4;
            string saved_id = settings.get_string ("video-codec", "h264");
            for (uint i = 0; i < codecs.length; i++) {
                if (codecs.get (i).id == saved_id) {
                    codec = codecs.get (i).codec;
                    container = codecs.get (i).container;
                    break;
                }
            }

            Gst.ExportPreset preset = selected_preset ();
            string? videos_dir = GLib.Environment.get_user_special_dir (GLib.UserDirectory.VIDEOS);
            if (videos_dir == null) videos_dir = "/tmp";
            var now = new GLib.DateTime.now_local ();
            string ts = now.format ("%Y-%m-%d_%H-%M-%S") ?? "edited";
            string ext = Gst.ffmpeg_available ()
                ? Gst.export_preset_extension (preset)
                : Gst.get_extension_for_container (container);
            string out_path = GLib.Path.build_filename (videos_dir, "RecGo-Edit-%s.%s".printf (ts, ext));

            Gst.EditSegment[] segs = timeline.get_active_segments ();
            if (segs.length == 0) {
                toast_requested ("No active segments to export");
                return;
            }

            try {
                is_exporting = true;
                btn_export.set_sensitive (false);
                btn_cancel_export.set_visible (true);
                export_progress.set_fraction (0.0);
                export_progress.set_visible (true);
                last_export_path = out_path;
                editor.export_with_preset_async (active_clip_path,
                                                 out_path,
                                                 segs,
                                                 preset,
                                                 norm_check.get_active (),
                                                 denoise_check.get_active (),
                                                 codec,
                                                 container);
            } catch (GLib.Error e) {
                is_exporting = false;
                btn_export.set_sensitive (true);
                btn_cancel_export.set_visible (false);
                export_progress.set_visible (false);
                toast_requested ("Export error: %s".printf (e.message));
            }
        }
    }
}

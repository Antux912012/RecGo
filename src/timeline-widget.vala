namespace RecGo {

    public class TimelineSegment : GLib.Object {
        public int64 start_ms { get; set; }
        public int64 end_ms { get; set; }

        public TimelineSegment (int64 start_ms, int64 end_ms) {
            this.start_ms = start_ms;
            this.end_ms = end_ms;
        }
    }

    public class TimelineMarker : GLib.Object {
        public int64 pos_ms { get; set; }
        public string label { get; set; }

        public TimelineMarker (int64 pos_ms, string label) {
            this.pos_ms = pos_ms;
            this.label = label;
        }
    }

    public class TimelineWidget : Gtk.Widget {
        public int64 duration_ms { get; private set; default = 0; }
        public int64 position_ms { get; private set; default = 0; }
        public int64 in_point_ms { get; private set; default = 0; }
        public int64 out_point_ms { get; private set; default = 0; }

        public signal void seek_requested (int64 pos_ms);
        public signal void range_changed (int64 in_ms, int64 out_ms);
        public signal void segments_changed ();

        private GLib.GenericArray<TimelineSegment> segments = new GLib.GenericArray<TimelineSegment> ();
        private GLib.GenericArray<TimelineMarker> markers = new GLib.GenericArray<TimelineMarker> ();
        private GLib.GenericArray<GLib.GenericArray<TimelineSegment>> undo_stack = new GLib.GenericArray<GLib.GenericArray<TimelineSegment>> ();
        private GLib.GenericArray<GLib.GenericArray<TimelineSegment>> redo_stack = new GLib.GenericArray<GLib.GenericArray<TimelineSegment>> ();

        private enum DragTarget { NONE, PLAYHEAD, IN_HANDLE, OUT_HANDLE }
        private DragTarget drag_target = DragTarget.NONE;

        private const float RULER_H = 26.0f;
        private const float PAD_X = 14.0f;

        construct {
            hexpand = true;
            vexpand = false;
            set_size_request (-1, 136);
            overflow = Gtk.Overflow.HIDDEN;

            var click = new Gtk.GestureClick ();
            click.pressed.connect ((n_press, x, y) => {
                if (duration_ms <= 0)
                    return;
                int64 ms = x_to_ms ((float) x);
                position_ms = ms;
                seek_requested (ms);
                queue_draw ();
            });
            add_controller (click);

            var drag = new Gtk.GestureDrag ();
            drag.drag_begin.connect ((start_x, start_y) => {
                if (duration_ms <= 0) {
                    drag_target = DragTarget.NONE;
                    return;
                }
                float in_x = ms_to_x (in_point_ms);
                float out_x = ms_to_x (out_point_ms);
                if (Math.fabsf ((float) start_x - in_x) <= 12.0f && start_y >= RULER_H) {
                    drag_target = DragTarget.IN_HANDLE;
                } else if (Math.fabsf ((float) start_x - out_x) <= 12.0f && start_y >= RULER_H) {
                    drag_target = DragTarget.OUT_HANDLE;
                } else {
                    drag_target = DragTarget.PLAYHEAD;
                    int64 ms = x_to_ms ((float) start_x);
                    position_ms = ms;
                    seek_requested (ms);
                    queue_draw ();
                }
            });

            drag.drag_update.connect ((offset_x, offset_y) => {
                if (duration_ms <= 0 || drag_target == DragTarget.NONE)
                    return;
                double sx = 0, sy = 0;
                drag.get_start_point (out sx, out sy);
                int64 ms = x_to_ms ((float) (sx + offset_x));

                if (drag_target == DragTarget.IN_HANDLE) {
                    in_point_ms = int64.min (ms, int64.max (0, out_point_ms - 500));
                    range_changed (in_point_ms, out_point_ms);
                } else if (drag_target == DragTarget.OUT_HANDLE) {
                    out_point_ms = int64.max (ms, int64.min (duration_ms, in_point_ms + 500));
                    range_changed (in_point_ms, out_point_ms);
                } else {
                    position_ms = ms;
                    seek_requested (ms);
                }
                queue_draw ();
            });

            drag.drag_end.connect (() => {
                drag_target = DragTarget.NONE;
            });
            add_controller (drag);
        }

        private GLib.GenericArray<TimelineSegment> snapshot_segments () {
            var copy = new GLib.GenericArray<TimelineSegment> ();
            for (uint i = 0; i < segments.length; i++) {
                var s = segments.get (i);
                copy.add (new TimelineSegment (s.start_ms, s.end_ms));
            }
            return copy;
        }

        private void push_undo_snapshot () {
            undo_stack.add (snapshot_segments ());
            if (undo_stack.length > 50) {
                undo_stack.remove_index (0);
            }
            redo_stack.remove_range (0, redo_stack.length);
        }

        public bool undo () {
            if (undo_stack.length == 0) return false;
            redo_stack.add (snapshot_segments ());
            segments = undo_stack.get (undo_stack.length - 1);
            undo_stack.remove_index (undo_stack.length - 1);
            segments_changed ();
            queue_draw ();
            return true;
        }

        public bool redo () {
            if (redo_stack.length == 0) return false;
            undo_stack.add (snapshot_segments ());
            segments = redo_stack.get (redo_stack.length - 1);
            redo_stack.remove_index (redo_stack.length - 1);
            segments_changed ();
            queue_draw ();
            return true;
        }

        public void load_duration_ms (int64 dur_ms) {
            duration_ms = int64.max (0, dur_ms);
            in_point_ms = 0;
            out_point_ms = duration_ms;
            position_ms = 0;
            segments.remove_range (0, segments.length);
            undo_stack.remove_range (0, undo_stack.length);
            redo_stack.remove_range (0, redo_stack.length);
            if (duration_ms > 0) {
                segments.add (new TimelineSegment (0, duration_ms));
            }
            markers.remove_range (0, markers.length);
            segments_changed ();
            queue_draw ();
        }

        public void update_position_ms (int64 pos_ms) {
            if (duration_ms <= 0) {
                position_ms = 0;
            } else {
                position_ms = pos_ms.clamp (0, duration_ms);
            }
            queue_draw ();
        }

        public void set_in_point_at_playhead () {
            if (duration_ms <= 0) return;
            in_point_ms = int64.min (position_ms, int64.max (0, out_point_ms - 500));
            range_changed (in_point_ms, out_point_ms);
            queue_draw ();
        }

        public void set_out_point_at_playhead () {
            if (duration_ms <= 0) return;
            out_point_ms = int64.max (position_ms, int64.min (duration_ms, in_point_ms + 500));
            range_changed (in_point_ms, out_point_ms);
            queue_draw ();
        }

        public bool add_split_at_playhead () {
            if (duration_ms <= 0) return false;
            for (uint i = 0; i < segments.length; i++) {
                var seg = segments.get (i);
                if (position_ms > seg.start_ms + 150 && position_ms < seg.end_ms - 150) {
                    push_undo_snapshot ();
                    int64 orig_end = seg.end_ms;
                    seg.end_ms = position_ms;
                    var right = new TimelineSegment (position_ms, orig_end);
                    segments.insert ((int) i + 1, right);
                    segments_changed ();
                    queue_draw ();
                    return true;
                }
            }
            return false;
        }

        public bool ripple_delete_at_playhead () {
            if (duration_ms <= 0 || segments.length <= 1)
                return false;

            for (uint i = 0; i < segments.length; i++) {
                var seg = segments.get (i);
                if (position_ms >= seg.start_ms && position_ms <= seg.end_ms) {
                    push_undo_snapshot ();
                    segments.remove_index (i);
                    if (i < segments.length) {
                        position_ms = segments.get (i).start_ms;
                    } else if (segments.length > 0) {
                        position_ms = segments.get (segments.length - 1).end_ms;
                    }
                    seek_requested (position_ms);
                    segments_changed ();
                    queue_draw ();
                    return true;
                }
            }
            return false;
        }

        public void add_marker_at_playhead (string? label = null) {
            if (duration_ms <= 0) return;
            add_marker_at_ms (position_ms, label);
        }

        public void add_marker_at_ms (int64 ms, string? label = null) {
            int64 clamped = (duration_ms > 0) ? ms.clamp (0, duration_ms) : int64.max (0, ms);
            string text = (label != null && label != "")
                ? label
                : "M%u".printf (markers.length + 1);
            markers.add (new TimelineMarker (clamped, text));
            queue_draw ();
        }

        public uint get_active_segment_count () {
            return get_active_segments ().length;
        }

        public uint get_marker_count () {
            return markers.length;
        }

        public Gst.EditSegment[] get_active_segments () {
            var out = new GLib.GenericArray<Gst.EditSegment?> ();
            for (uint i = 0; i < segments.length; i++) {
                var seg = segments.get (i);
                int64 s = int64.max (seg.start_ms, in_point_ms);
                int64 e = int64.min (seg.end_ms, out_point_ms);
                if (e > s + 50) {
                    Gst.EditSegment es = { (uint64) s, (uint64) e };
                    out.add (es);
                }
            }
            if (out.length == 0 && out_point_ms > in_point_ms) {
                Gst.EditSegment fallback = { (uint64) in_point_ms, (uint64) out_point_ms };
                out.add (fallback);
            }
            Gst.EditSegment[] arr = new Gst.EditSegment[out.length];
            for (uint i = 0; i < out.length; i++) {
                arr[i] = out.get (i);
            }
            return arr;
        }

        public void reset_trim () {
            in_point_ms = 0;
            out_point_ms = duration_ms;
            segments.remove_range (0, segments.length);
            if (duration_ms > 0) {
                segments.add (new TimelineSegment (0, duration_ms));
            }
            range_changed (in_point_ms, out_point_ms);
            segments_changed ();
            queue_draw ();
        }

        private float track_width () {
            return float.max (40.0f, (float) get_width () - PAD_X * 2.0f);
        }

        private float ms_to_x (int64 ms) {
            if (duration_ms <= 0) return PAD_X;
            double frac = ((double) ms / (double) duration_ms).clamp (0.0, 1.0);
            return PAD_X + (float) frac * track_width ();
        }

        private int64 x_to_ms (float x) {
            if (duration_ms <= 0) return 0;
            double frac = ((double) (x - PAD_X) / (double) track_width ()).clamp (0.0, 1.0);
            return (int64) Math.llround (frac * (double) duration_ms);
        }

        private static Gdk.RGBA rgba (float r, float g, float b, float a) {
            return { r, g, b, a };
        }

        public override void snapshot (Gtk.Snapshot snapshot) {
            float w = (float) get_width ();
            float h = (float) get_height ();
            if (w <= 0 || h <= 0) return;

            var bg = Graphene.Rect ().init (0, 0, w, h);
            snapshot.append_color (rgba (0.10f, 0.11f, 0.14f, 1.0f), bg);

            var ruler_rect = Graphene.Rect ().init (0, 0, w, RULER_H);
            snapshot.append_color (rgba (0.07f, 0.08f, 0.10f, 1.0f), ruler_rect);

            float tw = track_width ();
            float v1_y = RULER_H + 8.0f;
            float track_h = 42.0f;
            float a1_y = v1_y + track_h + 6.0f;

            // Track backgrounds
            snapshot.append_color (rgba (0.14f, 0.16f, 0.20f, 1.0f), Graphene.Rect ().init (PAD_X, v1_y, tw, track_h));
            snapshot.append_color (rgba (0.14f, 0.16f, 0.20f, 1.0f), Graphene.Rect ().init (PAD_X, a1_y, tw, track_h));

            // Ruler ticks
            int ticks = 8;
            var pango_ctx = get_pango_context ();
            var font = new Pango.FontDescription ();
            font.set_family ("monospace");
            font.set_size (8 * Pango.SCALE);

            for (int i = 0; i <= ticks; i++) {
                float tx = PAD_X + tw * ((float) i / (float) ticks);
                snapshot.append_color (rgba (0.45f, 0.50f, 0.60f, 0.65f), Graphene.Rect ().init (tx, RULER_H - 6.0f, 1.0f, 6.0f));
                if (duration_ms > 0 && i < ticks) {
                    int64 t_ms = (int64) ((double) duration_ms * ((double) i / (double) ticks));
                    int secs = (int) (t_ms / 1000);
                    var lbl = new Pango.Layout (pango_ctx);
                    lbl.set_font_description (font);
                    lbl.set_text ("%02d:%02d".printf (secs / 60, secs % 60), -1);
                    snapshot.save ();
                    snapshot.translate (Graphene.Point ().init (tx + 3.0f, 4.0f));
                    snapshot.append_layout (lbl, rgba (0.68f, 0.72f, 0.80f, 0.85f));
                    snapshot.restore ();
                }
            }

            if (duration_ms > 0) {
                float in_x = ms_to_x (in_point_ms);
                float out_x = ms_to_x (out_point_ms);

                // Draw each active segment on V1 & A1
                for (uint i = 0; i < segments.length; i++) {
                    var seg = segments.get (i);
                    int64 cs = int64.max (seg.start_ms, in_point_ms);
                    int64 ce = int64.min (seg.end_ms, out_point_ms);
                    if (ce <= cs) continue;

                    float sx = ms_to_x (cs);
                    float ex = ms_to_x (ce);
                    float sw = float.max (4.0f, ex - sx);
                    bool selected = (position_ms >= cs && position_ms <= ce);

                    var v1_rect = Graphene.Rect ().init (sx, v1_y + 2.0f, sw, track_h - 4.0f);
                    var v1_round = Gsk.RoundedRect ().init_from_rect (v1_rect, 5.0f);
                    snapshot.push_rounded_clip (v1_round);
                    snapshot.append_color (selected ? rgba (0.24f, 0.50f, 0.84f, 0.94f) : rgba (0.18f, 0.38f, 0.66f, 0.88f), v1_rect);
                    snapshot.pop ();
                    var v1_bc = selected ? rgba (0.58f, 0.78f, 1.0f, 0.98f) : rgba (0.40f, 0.60f, 0.86f, 0.85f);
                    snapshot.append_border (v1_round, { 1.5f, 1.5f, 1.5f, 1.5f }, { v1_bc, v1_bc, v1_bc, v1_bc });

                    var a1_rect = Graphene.Rect ().init (sx, a1_y + 2.0f, sw, track_h - 4.0f);
                    var a1_round = Gsk.RoundedRect ().init_from_rect (a1_rect, 5.0f);
                    snapshot.push_rounded_clip (a1_round);
                    snapshot.append_color (selected ? rgba (0.18f, 0.62f, 0.50f, 0.94f) : rgba (0.14f, 0.48f, 0.39f, 0.88f), a1_rect);
                    snapshot.pop ();
                    var a1_bc = selected ? rgba (0.42f, 0.88f, 0.74f, 0.98f) : rgba (0.30f, 0.70f, 0.58f, 0.85f);
                    snapshot.append_border (a1_round, { 1.5f, 1.5f, 1.5f, 1.5f }, { a1_bc, a1_bc, a1_bc, a1_bc });

                    if (sw > 28.0f) {
                        draw_track_label (snapshot, pango_ctx, font, "V%u".printf (i + 1), sx + 6.0f, v1_y + 13.0f);
                        draw_track_label (snapshot, pango_ctx, font, "A%u".printf (i + 1), sx + 6.0f, a1_y + 13.0f);
                    }
                }

                // Timeline markers (cyan/amber flags)
                for (uint i = 0; i < markers.length; i++) {
                    var m = markers.get (i);
                    float mx = ms_to_x (m.pos_ms);
                    snapshot.append_color (rgba (0.53f, 0.75f, 0.82f, 0.92f),
                                           Graphene.Rect ().init (mx - 1.0f, RULER_H - 8.0f, 2.0f, h - RULER_H + 4.0f));
                    var tag = Graphene.Rect ().init (mx - 4.0f, RULER_H - 12.0f, 8.0f, 8.0f);
                    var tag_round = Gsk.RoundedRect ().init_from_rect (tag, 2.0f);
                    snapshot.push_rounded_clip (tag_round);
                    snapshot.append_color (rgba (0.53f, 0.75f, 0.82f, 1.0f), tag);
                    snapshot.pop ();
                }

                // In / Out trim handles
                snapshot.append_color (rgba (0.96f, 0.98f, 1.0f, 0.95f),
                                       Graphene.Rect ().init (in_x - 2.0f, v1_y, 4.0f, (a1_y + track_h) - v1_y));
                snapshot.append_color (rgba (0.96f, 0.98f, 1.0f, 0.95f),
                                       Graphene.Rect ().init (out_x - 2.0f, v1_y, 4.0f, (a1_y + track_h) - v1_y));

                // Playhead
                float px = ms_to_x (position_ms);
                snapshot.append_color (rgba (0.93f, 0.20f, 0.23f, 1.0f),
                                       Graphene.Rect ().init (px - 1.0f, 4.0f, 2.0f, h - 4.0f));
                var head_rect = Graphene.Rect ().init (px - 6.0f, 2.0f, 12.0f, 12.0f);
                var head_round = Gsk.RoundedRect ().init_from_rect (head_rect, 3.0f);
                snapshot.push_rounded_clip (head_round);
                snapshot.append_color (rgba (0.93f, 0.20f, 0.23f, 1.0f), head_rect);
                snapshot.pop ();
            }
        }

        private static void draw_track_label (Gtk.Snapshot snapshot,
                                              Pango.Context ctx,
                                              Pango.FontDescription font,
                                              string text,
                                              float x,
                                              float y) {
            var lbl = new Pango.Layout (ctx);
            lbl.set_font_description (font);
            lbl.set_text (text, -1);
            snapshot.save ();
            snapshot.translate (Graphene.Point ().init (x, y));
            snapshot.append_layout (lbl, rgba (1.0f, 1.0f, 1.0f, 0.92f));
            snapshot.restore ();
        }
    }
}

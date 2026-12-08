namespace RecGo {

    public class WelcomeTourDialog : Adw.Dialog {
        private SafeSettings settings;
        private GLib.GenericArray<Gst.CodecInfo> supported_codecs;
        private Adw.Carousel carousel;
        private Gtk.Button btn_prev;
        private Gtk.Button btn_next;
        private bool settings_dirty = false;

        public signal void preferences_applied ();

        public WelcomeTourDialog (SafeSettings settings,
                                  GLib.GenericArray<Gst.CodecInfo> supported_codecs) {
            this.settings = settings;
            this.supported_codecs = supported_codecs;
            set_title ("Welcome to RecGo");
            set_content_width (540);
            set_content_height (520);
            build_ui ();
        }

        private void build_ui () {
            var toolbar_view = new Adw.ToolbarView ();
            var header = new Adw.HeaderBar ();
            header.set_show_end_title_buttons (true);
            toolbar_view.add_top_bar (header);

            var root = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            root.set_margin_top (8);
            root.set_margin_bottom (16);
            root.set_margin_start (20);
            root.set_margin_end (20);

            carousel = new Adw.Carousel ();
            carousel.set_hexpand (true);
            carousel.set_vexpand (true);
            carousel.set_allow_scroll_wheel (true);

            carousel.append (build_page_capture ());
            carousel.append (build_page_audio_quality ());
            carousel.append (build_page_edit_live ());

            root.append (carousel);

            var dots = new Adw.CarouselIndicatorDots ();
            dots.set_carousel (carousel);
            root.append (dots);

            var nav = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 10);
            var startup_box = new Gtk.Box (Gtk.Orientation.HORIZONTAL, 8);
            startup_box.set_hexpand (true);
            var startup_lbl = new Gtk.Label ("Show on startup");
            startup_lbl.add_css_class ("dim-label");
            var startup_sw = new Gtk.Switch ();
            startup_sw.set_active (settings.get_boolean ("show-welcome-tour", true));
            startup_sw.set_valign (Gtk.Align.CENTER);
            startup_sw.notify["active"].connect (() => {
                settings.set_boolean ("show-welcome-tour", startup_sw.get_active ());
            });
            startup_box.append (startup_sw);
            startup_box.append (startup_lbl);
            nav.append (startup_box);

            btn_prev = new Gtk.Button.with_label ("Back");
            btn_prev.set_sensitive (false);
            btn_prev.clicked.connect (() => {
                uint pos = (uint) Math.round (carousel.get_position ());
                if (pos > 0) {
                    carousel.scroll_to (carousel.get_nth_page (pos - 1), true);
                }
            });
            nav.append (btn_prev);

            this.closed.connect (() => {
                if (settings_dirty) {
                    settings_dirty = false;
                    preferences_applied ();
                }
            });

            btn_next = new Gtk.Button.with_label ("Next");
            btn_next.add_css_class ("suggested-action");
            btn_next.clicked.connect (() => {
                uint pos = (uint) Math.round (carousel.get_position ());
                uint n = carousel.get_n_pages ();
                if (pos + 1 < n) {
                    carousel.scroll_to (carousel.get_nth_page (pos + 1), true);
                } else {
                    close ();
                }
            });
            nav.append (btn_next);

            carousel.page_changed.connect ((idx) => {
                uint n = carousel.get_n_pages ();
                btn_prev.set_sensitive (idx > 0);
                btn_next.set_label ((idx + 1 >= n) ? "Get Started" : "Next");
            });

            root.append (nav);
            toolbar_view.set_content (root);
            set_child (toolbar_view);
        }

        private Gtk.Widget build_page_capture () {
            var page = make_tour_page (
                "camera-video-symbolic",
                "Studio Capture & Layout",
                "Choose how RecGo composes your screen, webcam Picture-in-Picture, and countdown timer."
            );

            var group = new Adw.PreferencesGroup ();
            group.set_title ("Quick Capture Setup");

            string[] layout_labels = { "Desktop + PiP", "Screen Only", "Camera Only", "Side-by-Side" };
            string[] layout_keys = { "desktop-pip", "screen-only", "camera-only", "side-by-side" };
            var layout_row = new Adw.ComboRow ();
            layout_row.set_title ("Default Layout");
            layout_row.set_model (new Gtk.StringList (layout_labels));
            string saved_layout = settings.get_string ("layout-preset", "desktop-pip");
            for (uint i = 0; i < layout_keys.length; i++) {
                if (layout_keys[i] == saved_layout) {
                    layout_row.set_selected (i);
                    break;
                }
            }
            layout_row.notify["selected"].connect (() => {
                uint sel = layout_row.get_selected ();
                if (sel < layout_keys.length) {
                    settings.set_string ("layout-preset", layout_keys[sel]);
                    settings_dirty = true;
                }
            });
            group.add (layout_row);

            string[] cd_labels = { "3 seconds", "5 seconds", "10 seconds", "No delay" };
            uint[] cd_vals = { 3, 5, 10, 0 };
            var cd_row = new Adw.ComboRow ();
            cd_row.set_title ("Countdown Timer");
            cd_row.set_model (new Gtk.StringList (cd_labels));
            uint saved_cd = settings.get_uint ("countdown-seconds", 3);
            for (uint i = 0; i < cd_vals.length; i++) {
                if (cd_vals[i] == saved_cd) {
                    cd_row.set_selected (i);
                    break;
                }
            }
            cd_row.notify["selected"].connect (() => {
                uint sel = cd_row.get_selected ();
                if (sel < cd_vals.length) {
                    settings.set_uint ("countdown-seconds", cd_vals[sel]);
                    settings_dirty = true;
                }
            });
            group.add (cd_row);

            page.append (group);
            return page;
        }

        private Gtk.Widget build_page_audio_quality () {
            var page = make_tour_page (
                "audio-input-microphone-symbolic",
                "Microphone & Video Quality",
                "Enable microphone capture and pick your hardware-accelerated encoder and frame rate."
            );

            var group = new Adw.PreferencesGroup ();
            group.set_title ("Audio & Encoder");

            var mic_row = new Adw.SwitchRow ();
            mic_row.set_title ("Record Microphone Audio");
            mic_row.set_active (settings.get_boolean ("mic-enabled", true));
            mic_row.notify["active"].connect (() => {
                settings.set_boolean ("mic-enabled", mic_row.get_active ());
                settings_dirty = true;
            });
            group.add (mic_row);

            if (supported_codecs.length > 0) {
                var codec_names = new string[supported_codecs.length];
                string saved_id = settings.get_string ("video-codec", "h264");
                uint sel_idx = 0;
                for (uint i = 0; i < supported_codecs.length; i++) {
                    unowned var c = supported_codecs.get (i);
                    codec_names[i] = c.display_name;
                    if (c.id == saved_id) {
                        sel_idx = i;
                    }
                }
                var codec_row = new Adw.ComboRow ();
                codec_row.set_title ("Video Encoder");
                codec_row.set_model (new Gtk.StringList (codec_names));
                codec_row.set_selected (sel_idx);
                codec_row.notify["selected"].connect (() => {
                    uint sel = codec_row.get_selected ();
                    if (sel < supported_codecs.length) {
                        unowned var c = supported_codecs.get (sel);
                        settings.set_string ("video-codec", c.id);
                        settings.set_string ("container-format", Gst.get_extension_for_container (c.container));
                        settings_dirty = true;
                    }
                });
                group.add (codec_row);
            }

            string[] fps_labels = { "30 fps", "60 fps", "24 fps" };
            uint[] fps_vals = { 30, 60, 24 };
            var fps_row = new Adw.ComboRow ();
            fps_row.set_title ("Target Frame Rate");
            fps_row.set_model (new Gtk.StringList (fps_labels));
            uint saved_fps = settings.get_uint ("target-fps", 30);
            for (uint i = 0; i < fps_vals.length; i++) {
                if (fps_vals[i] == saved_fps) {
                    fps_row.set_selected (i);
                    break;
                }
            }
            fps_row.notify["selected"].connect (() => {
                uint sel = fps_row.get_selected ();
                if (sel < fps_vals.length) {
                    settings.set_uint ("target-fps", fps_vals[sel]);
                    settings_dirty = true;
                }
            });
            group.add (fps_row);

            page.append (group);
            return page;
        }

        private Gtk.Widget build_page_edit_live () {
            var page = make_tour_page (
                "network-transmit-symbolic",
                "Edit, Chapters & Go Live",
                "Mark live chapters (Ctrl+Alt+Shift+M), trim clips in Edit mode (including Vertical 9:16), or stream straight to YouTube Live and Twitch.tv."
            );

            var group = new Adw.PreferencesGroup ();
            group.set_title ("Ready to Create");

            var row1 = new Adw.ActionRow ();
            row1.set_title ("Live Streaming (YouTube & Twitch)");
            row1.set_subtitle ("Click the Broadcast icon in the top bar, choose your platform, paste your stream key, and toggle Go Live.");
            row1.add_prefix (new Gtk.Image.from_icon_name ("network-transmit-symbolic"));
            group.add (row1);

            var row2 = new Adw.ActionRow ();
            row2.set_title ("Built-in Timeline Editor");
            row2.set_subtitle ("Switch to Edit in the header bar to trim, split, and export 16:9 or Vertical 9:16 videos with embedded chapters.");
            row2.add_prefix (new Gtk.Image.from_icon_name ("video-x-generic-symbolic"));
            group.add (row2);

            page.append (group);
            return page;
        }

        private static Gtk.Box make_tour_page (string icon_name, string title_text, string desc_text) {
            var box = new Gtk.Box (Gtk.Orientation.VERTICAL, 12);
            box.set_margin_top (12);
            box.set_margin_bottom (8);
            box.set_margin_start (8);
            box.set_margin_end (8);
            box.set_valign (Gtk.Align.START);

            var icon = new Gtk.Image.from_icon_name (icon_name);
            icon.set_pixel_size (48);
            icon.add_css_class ("accent");
            box.append (icon);

            var title = new Gtk.Label (title_text);
            title.add_css_class ("title-2");
            title.set_wrap (true);
            title.set_justify (Gtk.Justification.CENTER);
            box.append (title);

            var desc = new Gtk.Label (desc_text);
            desc.add_css_class ("dim-label");
            desc.set_wrap (true);
            desc.set_justify (Gtk.Justification.CENTER);
            box.append (desc);

            return box;
        }
    }
}

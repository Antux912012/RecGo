#include "recgo-ffmpeg.h"
#include <glib/gstdio.h>
#include <string.h>

gboolean
recgo_ffmpeg_available (void)
{
    gchar *ffmpeg = g_find_program_in_path ("ffmpeg");
    gchar *ffprobe = g_find_program_in_path ("ffprobe");
    gboolean ok = (ffmpeg != NULL && ffprobe != NULL);
    g_free (ffmpeg);
    g_free (ffprobe);
    return ok;
}

const gchar *
recgo_export_preset_extension (RecGoExportPreset preset)
{
    switch (preset) {
    case RECGO_EXPORT_PRORES_MOV:
        return "mov";
    case RECGO_EXPORT_ARCHIVAL_FFV1:
        return "mkv";
    case RECGO_EXPORT_GIF_WEBP:
        return "webp";
    case RECGO_EXPORT_AUDIO_ONLY:
        return "m4a";
    case RECGO_EXPORT_VERTICAL_9_16:
    case RECGO_EXPORT_STREAM_COPY:
    case RECGO_EXPORT_H264_MP4:
    default:
        return "mp4";
    }
}

const gchar *
recgo_export_preset_label (RecGoExportPreset preset)
{
    switch (preset) {
    case RECGO_EXPORT_STREAM_COPY:
        return "Fast Stream Copy (MP4)";
    case RECGO_EXPORT_H264_MP4:
        return "Web / H.264 (MP4)";
    case RECGO_EXPORT_PRORES_MOV:
        return "ProRes 422 (MOV)";
    case RECGO_EXPORT_ARCHIVAL_FFV1:
        return "Archival Lossless FFV1 (MKV)";
    case RECGO_EXPORT_GIF_WEBP:
        return "Animated WebP";
    case RECGO_EXPORT_AUDIO_ONLY:
        return "Audio Only (AAC / M4A)";
    case RECGO_EXPORT_VERTICAL_9_16:
        return "Vertical 9:16 Shorts (MP4)";
    default:
        return "Web / H.264 (MP4)";
    }
}

static gboolean
validate_ffmpeg_path (const gchar *path)
{
    if (!path || !*path || *path == '-')
        return FALSE;
    if (strstr (path, "://") != NULL || g_str_has_prefix (path, "concat:"))
        return FALSE;
    for (const gchar *p = path; *p; p++) {
        if (g_ascii_iscntrl (*p))
            return FALSE;
    }
    return TRUE;
}

static gchar *
format_sec_ascii (guint64 ms)
{
    gchar buf[G_ASCII_DTOSTR_BUF_SIZE];
    g_ascii_formatd (buf, sizeof (buf), "%.3f", (gdouble) ms / 1000.0);
    return g_strdup (buf);
}

static gchar *
build_audio_filter_chain (const RecGoFfmpegExportOptions *opts)
{
    GString *af = g_string_new (NULL);
    if (opts->reduce_noise) {
        g_string_append (af, "highpass=f=80,afftdn=nf=-25");
    }
    if (opts->normalize_audio) {
        if (af->len > 0)
            g_string_append_c (af, ',');
        g_string_append (af, "loudnorm=I=-16:TP=-1.5:LRA=11");
    }
    return g_string_free (af, FALSE);
}

static gboolean
probe_has_audio (const gchar *input_path)
{
    gchar *ffprobe = g_find_program_in_path ("ffprobe");
    if (!ffprobe)
        return TRUE;

    const gchar *argv[] = {
        ffprobe, "-v", "error", "-select_streams", "a",
        "-show_entries", "stream=index", "-of", "csv=p=0",
        input_path, NULL
    };
    gchar *stdout_buf = NULL;
    gboolean has_audio = TRUE;
    GSubprocess *proc = g_subprocess_newv (argv, G_SUBPROCESS_FLAGS_STDOUT_PIPE | G_SUBPROCESS_FLAGS_STDERR_SILENCE, NULL);
    if (proc) {
        if (g_subprocess_communicate_utf8 (proc, NULL, NULL, &stdout_buf, NULL, NULL) &&
            g_subprocess_get_successful (proc)) {
            has_audio = (stdout_buf != NULL && g_strstrip (stdout_buf)[0] != '\0');
        }
        g_free (stdout_buf);
        g_object_unref (proc);
    }
    g_free (ffprobe);
    return has_audio;
}

GPtrArray *
recgo_ffmpeg_build_argv (const gchar *input_path,
                         const gchar *output_path,
                         const RecGoEditSegment *segments,
                         guint n_segments,
                         const RecGoFfmpegExportOptions *opts,
                         GError **error)
{
    if (!validate_ffmpeg_path (input_path) || !validate_ffmpeg_path (output_path)) {
        g_set_error (error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT, "Invalid input or output path");
        return NULL;
    }
    if (g_strcmp0 (input_path, output_path) == 0) {
        g_set_error (error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT,
                     "Output path must differ from source file");
        return NULL;
    }
    if (!segments || n_segments == 0) {
        g_set_error (error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT,
                     "At least one edit segment is required");
        return NULL;
    }

    for (guint i = 0; i < n_segments; i++) {
        if (segments[i].end_ms <= segments[i].start_ms) {
            g_set_error (error, G_IO_ERROR, G_IO_ERROR_INVALID_ARGUMENT,
                         "Segment %u has invalid range", i);
            return NULL;
        }
    }

    RecGoFfmpegExportOptions local_opts = {
        .preset = RECGO_EXPORT_H264_MP4,
        .normalize_audio = FALSE,
        .reduce_noise = FALSE
    };
    if (opts)
        local_opts = *opts;

    GPtrArray *argv = g_ptr_array_new_with_free_func (g_free);
    g_ptr_array_add (argv, g_strdup ("ffmpeg"));
    g_ptr_array_add (argv, g_strdup ("-y"));
    g_ptr_array_add (argv, g_strdup ("-hide_banner"));
    g_ptr_array_add (argv, g_strdup ("-loglevel"));
    g_ptr_array_add (argv, g_strdup ("error"));

    gboolean has_af = (local_opts.normalize_audio || local_opts.reduce_noise);
    gboolean can_stream_copy = (local_opts.preset == RECGO_EXPORT_STREAM_COPY && n_segments == 1 && !has_af);

    if (can_stream_copy) {
        gchar *ss = format_sec_ascii (segments[0].start_ms);
        gchar *to = format_sec_ascii (segments[0].end_ms);
        g_ptr_array_add (argv, g_strdup ("-ss"));
        g_ptr_array_add (argv, ss);
        g_ptr_array_add (argv, g_strdup ("-to"));
        g_ptr_array_add (argv, to);
        g_ptr_array_add (argv, g_strdup ("-i"));
        g_ptr_array_add (argv, g_strdup (input_path));
        g_ptr_array_add (argv, g_strdup ("-c"));
        g_ptr_array_add (argv, g_strdup ("copy"));
        g_ptr_array_add (argv, g_strdup ("-avoid_negative_ts"));
        g_ptr_array_add (argv, g_strdup ("make_zero"));
        g_ptr_array_add (argv, g_strdup (output_path));
        g_ptr_array_add (argv, NULL);
        return argv;
    }

    g_ptr_array_add (argv, g_strdup ("-i"));
    g_ptr_array_add (argv, g_strdup (input_path));

    gchar *chapters_path = g_strconcat (input_path, ".chapters.txt", NULL);
    gboolean has_chapters = (local_opts.preset != RECGO_EXPORT_GIF_WEBP &&
                             local_opts.preset != RECGO_EXPORT_AUDIO_ONLY &&
                             g_file_test (chapters_path, G_FILE_TEST_IS_REGULAR));
    if (has_chapters) {
        g_ptr_array_add (argv, g_strdup ("-i"));
        g_ptr_array_add (argv, chapters_path);
    } else {
        g_free (chapters_path);
    }

    gboolean want_video = (local_opts.preset != RECGO_EXPORT_AUDIO_ONLY);
    gboolean want_audio = (local_opts.preset != RECGO_EXPORT_GIF_WEBP) && probe_has_audio (input_path);
    gboolean need_even_dims = (local_opts.preset == RECGO_EXPORT_H264_MP4 ||
                               local_opts.preset == RECGO_EXPORT_STREAM_COPY ||
                               local_opts.preset == RECGO_EXPORT_GIF_WEBP);
    gboolean is_vertical = (local_opts.preset == RECGO_EXPORT_VERTICAL_9_16);

    GString *fc = g_string_new (NULL);
    GString *concat_inputs = g_string_new (NULL);

    for (guint i = 0; i < n_segments; i++) {
        gchar *s = format_sec_ascii (segments[i].start_ms);
        gchar *e = format_sec_ascii (segments[i].end_ms);
        if (want_video) {
            if (is_vertical) {
                g_string_append_printf (fc, "[0:v]trim=start=%s:end=%s,setpts=PTS-STARTPTS,crop=min(iw\\,ih*9/16):ih,scale=1080:1920:force_original_aspect_ratio=decrease,pad=1080:1920:(ow-iw)/2:(oh-ih)/2,setsar=1[v%u];", s, e, i);
            } else if (need_even_dims) {
                g_string_append_printf (fc, "[0:v]trim=start=%s:end=%s,setpts=PTS-STARTPTS,scale=trunc(iw/2)*2:trunc(ih/2)*2[v%u];", s, e, i);
            } else {
                g_string_append_printf (fc, "[0:v]trim=start=%s:end=%s,setpts=PTS-STARTPTS[v%u];", s, e, i);
            }
        }
        if (want_audio) {
            g_string_append_printf (fc, "[0:a]atrim=start=%s:end=%s,asetpts=PTS-STARTPTS[a%u];", s, e, i);
        }
        if (want_video)
            g_string_append_printf (concat_inputs, "[v%u]", i);
        if (want_audio)
            g_string_append_printf (concat_inputs, "[a%u]", i);
        g_free (s);
        g_free (e);
    }

    g_string_append_printf (fc, "%sconcat=n=%u:v=%d:a=%d",
                            concat_inputs->str,
                            n_segments,
                            want_video ? 1 : 0,
                            want_audio ? 1 : 0);
    g_string_free (concat_inputs, TRUE);

    if (want_video && want_audio) {
        if (has_af) {
            gchar *af = build_audio_filter_chain (&local_opts);
            g_string_append_printf (fc, "[vout][araw];[araw]%s[aout]", af);
            g_free (af);
        } else {
            g_string_append (fc, "[vout][aout]");
        }
    } else if (want_video) {
        g_string_append (fc, "[vout]");
    } else if (want_audio) {
        if (has_af) {
            gchar *af = build_audio_filter_chain (&local_opts);
            g_string_append_printf (fc, "[araw];[araw]%s[aout]", af);
            g_free (af);
        } else {
            g_string_append (fc, "[aout]");
        }
    }

    g_ptr_array_add (argv, g_strdup ("-filter_complex"));
    g_ptr_array_add (argv, g_string_free (fc, FALSE));

    if (want_video) {
        g_ptr_array_add (argv, g_strdup ("-map"));
        g_ptr_array_add (argv, g_strdup ("[vout]"));
    }
    if (want_audio) {
        g_ptr_array_add (argv, g_strdup ("-map"));
        g_ptr_array_add (argv, g_strdup ("[aout]"));
    }
    if (has_chapters) {
        g_ptr_array_add (argv, g_strdup ("-map_metadata"));
        g_ptr_array_add (argv, g_strdup ("1"));
    }

    switch (local_opts.preset) {
    case RECGO_EXPORT_PRORES_MOV:
        g_ptr_array_add (argv, g_strdup ("-c:v"));
        g_ptr_array_add (argv, g_strdup ("prores_ks"));
        g_ptr_array_add (argv, g_strdup ("-profile:v"));
        g_ptr_array_add (argv, g_strdup ("2"));
        g_ptr_array_add (argv, g_strdup ("-c:a"));
        g_ptr_array_add (argv, g_strdup ("pcm_s16le"));
        break;
    case RECGO_EXPORT_ARCHIVAL_FFV1:
        g_ptr_array_add (argv, g_strdup ("-c:v"));
        g_ptr_array_add (argv, g_strdup ("ffv1"));
        g_ptr_array_add (argv, g_strdup ("-level"));
        g_ptr_array_add (argv, g_strdup ("3"));
        g_ptr_array_add (argv, g_strdup ("-c:a"));
        g_ptr_array_add (argv, g_strdup ("flac"));
        break;
    case RECGO_EXPORT_GIF_WEBP:
        g_ptr_array_add (argv, g_strdup ("-c:v"));
        g_ptr_array_add (argv, g_strdup ("libwebp"));
        g_ptr_array_add (argv, g_strdup ("-loop"));
        g_ptr_array_add (argv, g_strdup ("0"));
        g_ptr_array_add (argv, g_strdup ("-q:v"));
        g_ptr_array_add (argv, g_strdup ("75"));
        break;
    case RECGO_EXPORT_AUDIO_ONLY:
        g_ptr_array_add (argv, g_strdup ("-vn"));
        g_ptr_array_add (argv, g_strdup ("-c:a"));
        g_ptr_array_add (argv, g_strdup ("aac"));
        g_ptr_array_add (argv, g_strdup ("-b:a"));
        g_ptr_array_add (argv, g_strdup ("192k"));
        break;
    case RECGO_EXPORT_VERTICAL_9_16:
    case RECGO_EXPORT_STREAM_COPY:
    case RECGO_EXPORT_H264_MP4:
    default:
        g_ptr_array_add (argv, g_strdup ("-c:v"));
        g_ptr_array_add (argv, g_strdup ("libx264"));
        g_ptr_array_add (argv, g_strdup ("-preset"));
        g_ptr_array_add (argv, g_strdup ("medium"));
        g_ptr_array_add (argv, g_strdup ("-crf"));
        g_ptr_array_add (argv, g_strdup ("18"));
        g_ptr_array_add (argv, g_strdup ("-pix_fmt"));
        g_ptr_array_add (argv, g_strdup ("yuv420p"));
        g_ptr_array_add (argv, g_strdup ("-c:a"));
        g_ptr_array_add (argv, g_strdup ("aac"));
        g_ptr_array_add (argv, g_strdup ("-b:a"));
        g_ptr_array_add (argv, g_strdup ("192k"));
        g_ptr_array_add (argv, g_strdup ("-movflags"));
        g_ptr_array_add (argv, g_strdup ("+faststart"));
        break;
    }

    g_ptr_array_add (argv, g_strdup (output_path));
    g_ptr_array_add (argv, NULL);
    return argv;
}

typedef struct {
    GSubprocess *proc;
    gchar *output_path;
} ExportTaskData;

static void
export_task_data_free (gpointer p)
{
    ExportTaskData *d = (ExportTaskData *) p;
    if (!d)
        return;
    g_clear_object (&d->proc);
    g_free (d->output_path);
    g_free (d);
}

static void
on_subprocess_done (GObject *source, GAsyncResult *res, gpointer user_data)
{
    GTask *task = G_TASK (user_data);
    GSubprocess *proc = G_SUBPROCESS (source);
    ExportTaskData *td = g_task_get_task_data (task);
    GError *err = NULL;

    if (!g_subprocess_communicate_utf8_finish (proc, res, NULL, NULL, &err)) {
        if (td && td->output_path)
            g_unlink (td->output_path);
        g_task_return_error (task, err);
    } else if (!g_subprocess_get_successful (proc)) {
        if (td && td->output_path)
            g_unlink (td->output_path);
        g_task_return_new_error (task, G_IO_ERROR, G_IO_ERROR_FAILED,
                                 "FFmpeg export exited with status %d",
                                 g_subprocess_get_exit_status (proc));
    } else {
        g_task_return_boolean (task, TRUE);
    }
    g_object_unref (task);
}

static void
on_cancellable_cancelled (GCancellable *cancellable, gpointer user_data)
{
    (void) cancellable;
    GSubprocess *proc = G_SUBPROCESS (user_data);
    if (proc)
        g_subprocess_force_exit (proc);
}

void
recgo_ffmpeg_export_async (const gchar *input_path,
                           const gchar *output_path,
                           const RecGoEditSegment *segments,
                           guint n_segments,
                           const RecGoFfmpegExportOptions *opts,
                           GCancellable *cancellable,
                           GAsyncReadyCallback callback,
                           gpointer user_data)
{
    GTask *task = g_task_new (NULL, cancellable, callback, user_data);
    GError *err = NULL;

    if (!recgo_ffmpeg_available ()) {
        g_task_return_new_error (task, G_IO_ERROR, G_IO_ERROR_NOT_FOUND,
                                 "ffmpeg and ffprobe are not installed in PATH");
        g_object_unref (task);
        return;
    }
    if (!input_path || !g_file_test (input_path, G_FILE_TEST_IS_REGULAR)) {
        g_task_return_new_error (task, G_IO_ERROR, G_IO_ERROR_NOT_FOUND,
                                 "Input file does not exist");
        g_object_unref (task);
        return;
    }

    GPtrArray *argv = recgo_ffmpeg_build_argv (input_path, output_path, segments, n_segments, opts, &err);
    if (!argv) {
        g_task_return_error (task, err);
        g_object_unref (task);
        return;
    }

    GSubprocess *proc = g_subprocess_newv ((const gchar * const *) argv->pdata,
                                           G_SUBPROCESS_FLAGS_STDERR_PIPE,
                                           &err);
    g_ptr_array_unref (argv);

    if (!proc) {
        g_task_return_error (task, err);
        g_object_unref (task);
        return;
    }

    ExportTaskData *td = g_new0 (ExportTaskData, 1);
    td->proc = g_object_ref (proc);
    td->output_path = g_strdup (output_path);
    g_task_set_task_data (task, td, export_task_data_free);

    if (cancellable) {
        g_cancellable_connect (cancellable, G_CALLBACK (on_cancellable_cancelled),
                               g_object_ref (proc), g_object_unref);
    }

    g_subprocess_communicate_utf8_async (proc, NULL, cancellable, on_subprocess_done, task);
    g_object_unref (proc);
}

gboolean
recgo_ffmpeg_export_finish (GAsyncResult *result, GError **error)
{
    g_return_val_if_fail (G_IS_TASK (result), FALSE);
    return g_task_propagate_boolean (G_TASK (result), error);
}

gboolean
recgo_ffmpeg_export_sync (const gchar *input_path,
                          const gchar *output_path,
                          const RecGoEditSegment *segments,
                          guint n_segments,
                          const RecGoFfmpegExportOptions *opts,
                          GError **error)
{
    if (!recgo_ffmpeg_available ()) {
        g_set_error (error, G_IO_ERROR, G_IO_ERROR_NOT_FOUND,
                     "ffmpeg and ffprobe are not installed in PATH");
        return FALSE;
    }
    if (!input_path || !g_file_test (input_path, G_FILE_TEST_IS_REGULAR)) {
        g_set_error (error, G_IO_ERROR, G_IO_ERROR_NOT_FOUND,
                     "Input file does not exist");
        return FALSE;
    }

    GPtrArray *argv = recgo_ffmpeg_build_argv (input_path, output_path, segments, n_segments, opts, error);
    if (!argv)
        return FALSE;

    GSubprocess *proc = g_subprocess_newv ((const gchar * const *) argv->pdata,
                                           G_SUBPROCESS_FLAGS_STDERR_PIPE,
                                           error);
    g_ptr_array_unref (argv);
    if (!proc)
        return FALSE;

    gchar *stderr_buf = NULL;
    gboolean ok = g_subprocess_communicate_utf8 (proc, NULL, NULL, NULL, &stderr_buf, error);
    if (ok && !g_subprocess_get_successful (proc)) {
        g_set_error (error, G_IO_ERROR, G_IO_ERROR_FAILED,
                     "FFmpeg export failed: %s",
                     (stderr_buf && *stderr_buf) ? g_strstrip (stderr_buf) : "unknown error");
        ok = FALSE;
    }
    g_free (stderr_buf);
    g_object_unref (proc);
    return ok;
}

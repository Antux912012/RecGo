#pragma once

#include <gio/gio.h>
#include <glib-object.h>

G_BEGIN_DECLS

typedef struct {
    guint64 start_ms;
    guint64 end_ms;
} RecGoEditSegment;

typedef enum {
    RECGO_EXPORT_STREAM_COPY = 0,
    RECGO_EXPORT_H264_MP4 = 1,
    RECGO_EXPORT_PRORES_MOV = 2,
    RECGO_EXPORT_ARCHIVAL_FFV1 = 3,
    RECGO_EXPORT_GIF_WEBP = 4,
    RECGO_EXPORT_AUDIO_ONLY = 5,
    RECGO_EXPORT_VERTICAL_9_16 = 6
} RecGoExportPreset;

typedef struct {
    RecGoExportPreset preset;
    gboolean normalize_audio; /* EBU R128 -16 LUFS via loudnorm */
    gboolean reduce_noise;    /* highpass=f=80,afftdn=nf=-25 */
} RecGoFfmpegExportOptions;

gboolean recgo_ffmpeg_available (void);

const gchar *recgo_export_preset_extension (RecGoExportPreset preset);
const gchar *recgo_export_preset_label (RecGoExportPreset preset);

/* Builds explicit argv (NULL-terminated inside GPtrArray) with zero shell invocation */
GPtrArray *recgo_ffmpeg_build_argv (const gchar *input_path,
                                    const gchar *output_path,
                                    const RecGoEditSegment *segments,
                                    guint n_segments,
                                    const RecGoFfmpegExportOptions *opts,
                                    GError **error);

void recgo_ffmpeg_export_async (const gchar *input_path,
                                const gchar *output_path,
                                const RecGoEditSegment *segments,
                                guint n_segments,
                                const RecGoFfmpegExportOptions *opts,
                                GCancellable *cancellable,
                                GAsyncReadyCallback callback,
                                gpointer user_data);

gboolean recgo_ffmpeg_export_finish (GAsyncResult *result,
                                     GError **error);

gboolean recgo_ffmpeg_export_sync (const gchar *input_path,
                                   const gchar *output_path,
                                   const RecGoEditSegment *segments,
                                   guint n_segments,
                                   const RecGoFfmpegExportOptions *opts,
                                   GError **error);

G_END_DECLS

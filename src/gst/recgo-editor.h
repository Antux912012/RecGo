#pragma once

#include "recgo-codecs.h"
#include "recgo-ffmpeg.h"
#include <glib-object.h>

G_BEGIN_DECLS

#define RECGO_TYPE_EDITOR (recgo_editor_get_type ())
G_DECLARE_FINAL_TYPE (RecGoEditor, recgo_editor, RECGO, EDITOR, GObject)

RecGoEditor *recgo_editor_new (void);

gboolean recgo_editor_export_async (RecGoEditor *self,
                                    const gchar *input_path,
                                    const gchar *output_path,
                                    const RecGoEditSegment *segments,
                                    guint n_segments,
                                    RecGoVideoCodec codec,
                                    RecGoContainerFormat container,
                                    GError **error);

gboolean recgo_editor_export_with_preset_async (RecGoEditor *self,
                                                const gchar *input_path,
                                                const gchar *output_path,
                                                const RecGoEditSegment *segments,
                                                guint n_segments,
                                                RecGoExportPreset preset,
                                                gboolean normalize_audio,
                                                gboolean reduce_noise,
                                                RecGoVideoCodec fallback_codec,
                                                RecGoContainerFormat fallback_container,
                                                GError **error);

void recgo_editor_cancel (RecGoEditor *self);

G_END_DECLS

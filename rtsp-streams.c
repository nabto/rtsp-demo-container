/*
 * rtsp-streams: A minimal RTSP server that serves one GStreamer launch line
 * per mount point. All policy (how many streams, which codec, which paths)
 * lives in run-stream.sh; this program only mounts what it is given.
 *
 * usage: rtsp-streams [-p PORT] [-a none|digest] [-u USER] [-P PASSWORD]
 *                     MOUNT PIPELINE [MOUNT PIPELINE ...]
 *
 * Example:
 *   rtsp-streams /live/1/1 "( videotestsrc is-live=true ! x264enc ! rtph264pay name=pay0 pt=96 )"
 */

#include <stdio.h>
#include <string.h>

#include <glib-unix.h>
#include <gst/gst.h>
#include <gst/rtsp-server/rtsp-server.h>

static gboolean on_signal(gpointer loop)
{
    g_print("rtsp-streams: stopping\n");
    g_main_loop_quit((GMainLoop *)loop);
    return G_SOURCE_REMOVE;
}

int main(int argc, char **argv)
{
    gchar *port = NULL;
    gchar *auth_mode = NULL;
    gchar *user = NULL;
    gchar *password = NULL;
    GOptionEntry entries[] = {
        {"port", 'p', 0, G_OPTION_ARG_STRING, &port, "Port to listen on (default: 8554)", "PORT"},
        {"auth", 'a', 0, G_OPTION_ARG_STRING, &auth_mode, "Authentication: none or digest (default: none)", "MODE"},
        {"user", 'u', 0, G_OPTION_ARG_STRING, &user, "Digest user name", "USER"},
        {"password", 'P', 0, G_OPTION_ARG_STRING, &password, "Digest password", "PASSWORD"},
        {NULL, 0, 0, G_OPTION_ARG_NONE, NULL, NULL, NULL}};
    GOptionContext *ctx = g_option_context_new("MOUNT PIPELINE [MOUNT PIPELINE ...]");
    GError *error = NULL;
    gboolean digest;
    GstRTSPServer *server;
    GstRTSPMountPoints *mounts;
    GMainLoop *loop;
    int i;

    g_option_context_add_main_entries(ctx, entries, NULL);
    g_option_context_add_group(ctx, gst_init_get_option_group());
    if (!g_option_context_parse(ctx, &argc, &argv, &error)) {
        g_printerr("rtsp-streams: %s\n", error->message);
        return 2;
    }
    g_option_context_free(ctx);

    if (argc < 3 || (argc - 1) % 2 != 0) {
        g_printerr("rtsp-streams: expected MOUNT PIPELINE pairs\n");
        return 2;
    }
    if (port == NULL) {
        port = g_strdup("8554");
    }
    if (auth_mode == NULL || strcmp(auth_mode, "none") == 0) {
        digest = FALSE;
    } else if (strcmp(auth_mode, "digest") == 0) {
        digest = TRUE;
        if (user == NULL || password == NULL || *user == '\0' || *password == '\0') {
            g_printerr("rtsp-streams: digest authentication needs --user and --password\n");
            return 2;
        }
    } else {
        g_printerr("rtsp-streams: unknown authentication mode %s\n", auth_mode);
        return 2;
    }

    loop = g_main_loop_new(NULL, FALSE);
    server = gst_rtsp_server_new();
    gst_rtsp_server_set_service(server, port);
    mounts = gst_rtsp_server_get_mount_points(server);

    for (i = 1; i + 1 < argc; i += 2) {
        const char *mount = argv[i];
        const char *pipeline = argv[i + 1];
        GstRTSPMediaFactory *factory = gst_rtsp_media_factory_new();

        if (mount[0] != '/') {
            g_printerr("rtsp-streams: mount %s must start with /\n", mount);
            return 2;
        }
        gst_rtsp_media_factory_set_launch(factory, pipeline);
        /* One encoder per mount, however many clients watch it */
        gst_rtsp_media_factory_set_shared(factory, TRUE);
        if (digest) {
            gst_rtsp_media_factory_add_role(factory, "user",
                GST_RTSP_PERM_MEDIA_FACTORY_ACCESS, G_TYPE_BOOLEAN, TRUE,
                GST_RTSP_PERM_MEDIA_FACTORY_CONSTRUCT, G_TYPE_BOOLEAN, TRUE, NULL);
        }
        gst_rtsp_mount_points_add_factory(mounts, mount, factory);
    }
    g_object_unref(mounts);

    if (digest) {
        GstRTSPAuth *auth = gst_rtsp_auth_new();
        GstRTSPToken *token = gst_rtsp_token_new(GST_RTSP_TOKEN_MEDIA_FACTORY_ROLE,
                                                 G_TYPE_STRING, "user", NULL);
        gst_rtsp_auth_set_supported_methods(auth, GST_RTSP_AUTH_DIGEST);
        gst_rtsp_auth_add_digest(auth, user, password, token);
        gst_rtsp_token_unref(token);
        gst_rtsp_server_set_auth(server, auth);
        g_object_unref(auth);
    }

    if (gst_rtsp_server_attach(server, NULL) == 0) {
        g_printerr("rtsp-streams: cannot listen on port %s\n", port);
        return 1;
    }
    /* Quit on SIGINT and SIGTERM: As PID 1 in a container the default
     * handlers do not apply, so docker stop would otherwise wait 10 s */
    g_unix_signal_add(SIGINT, on_signal, loop);
    g_unix_signal_add(SIGTERM, on_signal, loop);

    g_print("rtsp-streams: listening on port %s, authentication %s\n", port,
            digest ? "digest" : "none");
    g_main_loop_run(loop);

    g_main_loop_unref(loop);
    g_object_unref(server);
    return 0;
}

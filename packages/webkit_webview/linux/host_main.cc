// webkit_webview_host: runs one web view for the plugin in a process of its own, on the display
// its environment names (for embedding, a nested Wayland compositor). See host_protocol.h.

#include <gio/gio.h>
#include <glib-unix.h>
#include <gtk/gtk.h>

#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>

#include "host_protocol.h"
#include "webview_core.h"

namespace {

struct Host {
  GDBusConnection* connection = nullptr;
  std::unique_ptr<wkwv::WebviewCore> core;
  bool quitting = false;
};

void Quit(Host* host) {
  if (host->quitting) return;
  host->quitting = true;
  gtk_main_quit();
}

void EmitEvent(Host* host, const char* name, GVariant* args) {
  if (host->connection == nullptr || g_dbus_connection_is_closed(host->connection)) return;
  g_dbus_connection_emit_signal(host->connection, nullptr, wkwv::kHostObjectPath,
                                wkwv::kHostInterface, "Event",
                                g_variant_new("(s@a{sv})", name, args), nullptr);
}

void ReturnCall(GDBusMethodInvocation* invocation, GVariant* result, const char* code,
                const char* message) {
  GVariant* payload = result != nullptr ? result : wkwv::NewNull();
  g_dbus_method_invocation_return_value(
      invocation, g_variant_new("(b@vss)", code == nullptr, g_variant_new_variant(payload),
                                code != nullptr ? code : "", message != nullptr ? message : ""));
}

void HandleMethod(GDBusConnection*, const gchar*, const gchar*, const gchar*, const gchar* method,
                  GVariant* parameters, GDBusMethodInvocation* invocation, gpointer user_data) {
  auto* host = static_cast<Host*>(user_data);
  if (g_strcmp0(method, "Create") == 0) {
    if (host->core != nullptr || host->quitting) {
      g_dbus_method_invocation_return_error_literal(invocation, G_IO_ERROR, G_IO_ERROR_EXISTS,
                                                    "the web view was already created");
      return;
    }
    g_autoptr(GVariant) options = g_variant_get_child_value(parameters, 0);
    wkwv::WebviewOptions parsed = wkwv::WebviewOptions::FromVariant(options);
    parsed.kind = wkwv::WindowKind::kEmbedded;
    host->core = std::make_unique<wkwv::WebviewCore>(
        parsed, [host](const char* name, GVariant* args) { EmitEvent(host, name, args); },
        [host]() {
          // Deleting the core from its own destroy handler is what it expects. The close event
          // follows right after this returns, so quit from the main loop.
          host->core.reset();
          g_idle_add(
              [](gpointer data) -> gboolean {
                Quit(static_cast<Host*>(data));
                return G_SOURCE_REMOVE;
              },
              host);
        });
    g_dbus_method_invocation_return_value(invocation, nullptr);
    return;
  }
  if (g_strcmp0(method, "Call") == 0) {
    const gchar* name = nullptr;
    g_autoptr(GVariant) args = nullptr;
    g_variant_get(parameters, "(&s@a{sv})", &name, &args);
    if (host->core == nullptr) {
      // Closing a window that is already gone, or updating or answering navigation decisions for
      // it, is not an error.
      if (g_strcmp0(name, "close") == 0 || g_strcmp0(name, "completeNavigationRequest") == 0 ||
          g_strcmp0(name, "setNavigationRequestEnabled") == 0) {
        ReturnCall(invocation, nullptr, nullptr, nullptr);
      } else {
        ReturnCall(invocation, nullptr, "0", "the webview is closed");
      }
      return;
    }
    // Keeps the invocation until the reply, which may come later (cookies, scripts).
    g_object_ref(invocation);
    const bool known = host->core->Call(
        name, args, [invocation](GVariant* result, const char* code, const char* message) {
          ReturnCall(invocation, result, code, message);
        });
    if (!known) {
      ReturnCall(invocation, nullptr, "not_implemented", name);
    }
    return;
  }
  g_dbus_method_invocation_return_error(invocation, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_METHOD,
                                        "unknown method %s", method);
}

void OnConnectionClosed(GDBusConnection*, gboolean, GError*, gpointer user_data) {
  // The application went away (or closed this web view's connection).
  Quit(static_cast<Host*>(user_data));
}

}  // namespace

int main(int argc, char** argv) {
  int fd = -1;
  for (int i = 1; i < argc; ++i) {
    if (g_str_has_prefix(argv[i], "--fd=")) {
      fd = atoi(argv[i] + strlen("--fd="));
    } else if (g_str_has_prefix(argv[i], "--prgname=")) {
      g_set_prgname(argv[i] + strlen("--prgname="));
    }
  }
  if (fd < 0) {
    g_printerr("webkit_webview_host is started by the webkit_webview plugin.\n");
    return 2;
  }
  wkwv::PrepareProcess();
  if (!gtk_init_check(&argc, &argv)) {
    g_printerr("webkit_webview_host: cannot open the display\n");
    return 3;
  }

  g_autoptr(GError) error = nullptr;
  g_autoptr(GSocket) socket = g_socket_new_from_fd(fd, &error);
  if (socket == nullptr) {
    g_printerr("webkit_webview_host: %s\n", error->message);
    return 4;
  }
  g_autoptr(GSocketConnection) stream = g_socket_connection_factory_create_connection(socket);
  Host host;
  host.connection = g_dbus_connection_new_sync(
      G_IO_STREAM(stream), nullptr, G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT, nullptr,
      nullptr, &error);
  if (host.connection == nullptr) {
    g_printerr("webkit_webview_host: %s\n", error->message);
    return 4;
  }
  g_dbus_connection_set_exit_on_close(host.connection, FALSE);
  g_signal_connect(host.connection, "closed", G_CALLBACK(OnConnectionClosed), &host);

  g_autoptr(GDBusNodeInfo) node = g_dbus_node_info_new_for_xml(wkwv::kHostIntrospection, &error);
  static const GDBusInterfaceVTable kVTable = {HandleMethod, nullptr, nullptr, {nullptr}};
  if (node == nullptr ||
      g_dbus_connection_register_object(host.connection, wkwv::kHostObjectPath,
                                        node->interfaces[0], &kVTable, &host, nullptr,
                                        &error) == 0) {
    g_printerr("webkit_webview_host: %s\n", error != nullptr ? error->message : "no interface");
    return 4;
  }
  g_unix_signal_add(
      SIGTERM,
      [](gpointer data) -> gboolean {
        Quit(static_cast<Host*>(data));
        return G_SOURCE_REMOVE;
      },
      &host);
  g_unix_signal_add(
      SIGINT,
      [](gpointer data) -> gboolean {
        Quit(static_cast<Host*>(data));
        return G_SOURCE_REMOVE;
      },
      &host);

  gtk_main();

  // Deliver the last events (the close) before the connection goes away with the process.
  host.core.reset();
  g_dbus_connection_flush_sync(host.connection, nullptr, nullptr);
  g_object_unref(host.connection);
  return 0;
}

#ifndef WEBKIT_WEBVIEW_HOST_PROCESS_H_
#define WEBKIT_WEBVIEW_HOST_PROCESS_H_

#include <gio/gio.h>

#include <functional>
#include <map>
#include <memory>
#include <string>

#include "webview_core.h"

namespace wkwv {

// A web view in a webkit_webview_host process, started with the environment it is given (for
// embedding, one that points GTK at a nested Wayland display).
class HostProcess final : public std::enable_shared_from_this<HostProcess> {
 public:
  // |created| is called once: with nullptr when the web view exists, or with an error.
  using CreatedCallback = std::function<void(const char* error)>;

  // Spawns the host. Returns nullptr and sets |error| if it cannot be started. |options| is the
  // a{sv} for WebviewOptions; |sink| receives the web view's events. If the host goes away
  // without the window being closed (it crashed, or was killed), "onWebProcessTerminated"
  // (crashed) and "onWindowClose" are sent for it. |gone| runs last, once the process has exited
  // after creation; it may delete this object.
  static std::shared_ptr<HostProcess> Start(const std::map<std::string, std::string>& environment,
                                            GVariant* options, EventSink sink,
                                            CreatedCallback created, std::function<void()> gone,
                                            std::string* error);

  ~HostProcess();

  HostProcess(const HostProcess&) = delete;
  HostProcess& operator=(const HostProcess&) = delete;

  // Forwards a Dart WebkitWebview method. |args| is an a{sv} (floating references are taken).
  void Call(const char* method, GVariant* args, Reply reply);

  // Closes the window; the host exits afterwards. Kills it if it does not exit in time.
  void Close();

 private:
  HostProcess() = default;

  static void OnConnected(GObject* source, GAsyncResult* result, gpointer user_data);
  static void OnCreated(GObject* source, GAsyncResult* result, gpointer user_data);
  static void OnExited(GObject* source, GAsyncResult* result, gpointer user_data);
  static void OnEvent(GDBusConnection* connection, const gchar* sender, const gchar* path,
                      const gchar* interface, const gchar* signal, GVariant* parameters,
                      gpointer user_data);
  static void OnConnectionClosed(GDBusConnection* connection, gboolean remote_peer_vanished,
                                 GError* error, gpointer user_data);
  static gboolean OnCloseTimeout(gpointer user_data);

  void Fail(const char* error);
  void MaybeFinish();

  GSubprocess* process_ = nullptr;
  GDBusConnection* connection_ = nullptr;
  GCancellable* cancellable_ = nullptr;
  GVariant* options_ = nullptr;
  guint event_subscription_ = 0;
  gulong closed_handler_ = 0;
  guint close_timeout_ = 0;
  EventSink sink_;
  CreatedCallback created_callback_;
  std::function<void()> gone_;
  bool created_ = false;
  bool window_closed_ = false;
  bool exited_ = false;
  bool connection_closed_ = false;
  bool finished_ = false;
};

}  // namespace wkwv

#endif  // WEBKIT_WEBVIEW_HOST_PROCESS_H_

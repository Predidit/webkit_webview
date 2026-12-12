#include "host_process.h"

#include <dlfcn.h>
#include <link.h>
#include <signal.h>
#include <sys/auxv.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include <cerrno>
#include <utility>
#include <vector>

#include "host_protocol.h"

namespace wkwv {

namespace {

constexpr char kHostName[] = "webkit_webview_host";
// How long a host may take to exit after being asked to close its window.
constexpr guint kCloseTimeoutSeconds = 5;

using Weak = std::weak_ptr<HostProcess>;

void DeleteWeak(gpointer data, GClosure* = nullptr) { delete static_cast<Weak*>(data); }

bool IsFile(const std::string& path) { return g_file_test(path.c_str(), G_FILE_TEST_IS_REGULAR); }

// The host is installed next to this plugin's library (the bundle's lib directory).
std::string FindHost() {
  const char* configured = g_getenv("WEBKIT_WEBVIEW_HOST");
  if (configured != nullptr && *configured != '\0') return configured;
  Dl_info info;
  if (dladdr(reinterpret_cast<void*>(&FindHost), &info) != 0 && info.dli_fname != nullptr) {
    g_autofree gchar* directory = g_path_get_dirname(info.dli_fname);
    g_autofree gchar* path = g_build_filename(directory, kHostName, nullptr);
    if (IsFile(path)) return path;
  }
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  if (executable != nullptr) {
    g_autofree gchar* directory = g_path_get_dirname(executable);
    g_autofree gchar* path = g_build_filename(directory, "lib", kHostName, nullptr);
    if (IsFile(path)) return path;
  }
  return {};
}

// The dynamic loader of this process (its PT_INTERP), which can run the host even where it lost
// its executable bit, e.g. after being copied by a packaging tool.
std::string ProgramInterpreter() {
  const auto* headers = reinterpret_cast<const ElfW(Phdr)*>(getauxval(AT_PHDR));
  const size_t count = getauxval(AT_PHNUM);
  if (headers == nullptr) return {};
  uintptr_t bias = 0;
  for (size_t i = 0; i < count; ++i) {
    if (headers[i].p_type == PT_PHDR) {
      bias = reinterpret_cast<uintptr_t>(headers) - headers[i].p_vaddr;
    }
  }
  for (size_t i = 0; i < count; ++i) {
    if (headers[i].p_type == PT_INTERP) {
      return reinterpret_cast<const char*>(bias + headers[i].p_vaddr);
    }
  }
  return {};
}

void ChildSetup(gpointer) {
  // The host must not outlive the application, however that ends.
  prctl(PR_SET_PDEATHSIG, SIGTERM);
}

GVariant* EmptyDict() { return g_variant_new_array(G_VARIANT_TYPE("{sv}"), nullptr, 0); }

void SendTo(const EventSink& sink, const char* name, GVariant* args) {
  g_variant_ref_sink(args);
  sink(name, args);
  g_variant_unref(args);
}

void OnCallReply(GObject* source, GAsyncResult* result, gpointer user_data) {
  std::unique_ptr<Reply> reply(static_cast<Reply*>(user_data));
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) value =
      g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
  if (value == nullptr) {
    (*reply)(nullptr, "0", error != nullptr ? error->message : "the webview host is gone");
    return;
  }
  gboolean ok = FALSE;
  g_autoptr(GVariant) payload = nullptr;
  const gchar* code = nullptr;
  const gchar* message = nullptr;
  g_variant_get(value, "(b@v&s&s)", &ok, &payload, &code, &message);
  if (ok) {
    (*reply)(payload, nullptr, nullptr);
  } else {
    (*reply)(nullptr, code, message);
  }
}

}  // namespace

std::shared_ptr<HostProcess> HostProcess::Start(
    const std::map<std::string, std::string>& environment, GVariant* options, EventSink sink,
    CreatedCallback created, std::function<void()> gone, std::string* error) {
  const std::string host = FindHost();
  if (host.empty()) {
    *error = "webkit_webview_host was not found next to the plugin (set WEBKIT_WEBVIEW_HOST)";
    return nullptr;
  }
  std::vector<std::string> arguments;
  if (access(host.c_str(), X_OK) != 0) {
    const std::string interpreter = ProgramInterpreter();
    if (interpreter.empty()) {
      *error = host + " is not executable";
      return nullptr;
    }
    arguments.push_back(interpreter);
  }
  arguments.push_back(host);
  arguments.push_back("--fd=" + std::to_string(kHostSocketFd));
  // The same program name keeps WebKit's data and cache directories those of the application.
  const char* prgname = g_get_prgname();
  if (prgname != nullptr) arguments.push_back(std::string("--prgname=") + prgname);

  int sockets[2];
  if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sockets) != 0) {
    *error = std::string("socketpair failed: ") + g_strerror(errno);
    return nullptr;
  }

  std::vector<const gchar*> argv;
  for (const auto& argument : arguments) argv.push_back(argument.c_str());
  argv.push_back(nullptr);
  std::vector<std::string> variables;
  for (const auto& entry : environment) variables.push_back(entry.first + "=" + entry.second);
  std::vector<const gchar*> envp;
  for (const auto& variable : variables) envp.push_back(variable.c_str());
  envp.push_back(nullptr);

  g_autoptr(GSubprocessLauncher) launcher = g_subprocess_launcher_new(G_SUBPROCESS_FLAGS_NONE);
  g_subprocess_launcher_set_environ(launcher, const_cast<gchar**>(envp.data()));
  g_subprocess_launcher_take_fd(launcher, sockets[1], kHostSocketFd);
  g_subprocess_launcher_set_child_setup(launcher, ChildSetup, nullptr, nullptr);
  g_autoptr(GError) spawn_error = nullptr;
  GSubprocess* process = g_subprocess_launcher_spawnv(launcher, argv.data(), &spawn_error);
  if (process == nullptr) {
    close(sockets[0]);
    *error = std::string("cannot start ") + host + ": " + spawn_error->message;
    return nullptr;
  }

  g_autoptr(GError) socket_error = nullptr;
  g_autoptr(GSocket) socket = g_socket_new_from_fd(sockets[0], &socket_error);
  if (socket == nullptr) {
    close(sockets[0]);
    g_subprocess_force_exit(process);
    g_object_unref(process);
    *error = std::string("cannot use the host socket: ") + socket_error->message;
    return nullptr;
  }
  g_autoptr(GSocketConnection) stream = g_socket_connection_factory_create_connection(socket);

  std::shared_ptr<HostProcess> self(new HostProcess());
  self->process_ = process;
  self->cancellable_ = g_cancellable_new();
  self->options_ = g_variant_ref_sink(options);
  self->sink_ = std::move(sink);
  self->created_callback_ = std::move(created);
  self->gone_ = std::move(gone);

  g_subprocess_wait_async(process, self->cancellable_, OnExited, new Weak(self));
  g_autofree gchar* guid = g_dbus_generate_guid();
  g_dbus_connection_new(G_IO_STREAM(stream), guid,
                        static_cast<GDBusConnectionFlags>(
                            G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_SERVER |
                            G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_ALLOW_ANONYMOUS),
                        nullptr, self->cancellable_, OnConnected, new Weak(self));
  return self;
}

HostProcess::~HostProcess() {
  if (cancellable_ != nullptr) {
    g_cancellable_cancel(cancellable_);
    g_object_unref(cancellable_);
  }
  if (close_timeout_ != 0) g_source_remove(close_timeout_);
  if (connection_ != nullptr) {
    if (event_subscription_ != 0) {
      g_dbus_connection_signal_unsubscribe(connection_, event_subscription_);
    }
    if (closed_handler_ != 0) g_signal_handler_disconnect(connection_, closed_handler_);
    g_dbus_connection_close(connection_, nullptr, nullptr, nullptr);
    g_object_unref(connection_);
  }
  if (process_ != nullptr) {
    // GSubprocess reaps it.
    if (!exited_) g_subprocess_send_signal(process_, SIGTERM);
    g_object_unref(process_);
  }
  if (options_ != nullptr) g_variant_unref(options_);
}

void HostProcess::Call(const char* method, GVariant* args, Reply reply) {
  if (connection_ == nullptr || !created_ || exited_) {
    g_variant_unref(g_variant_ref_sink(args));
    reply(nullptr, "0", "the webview is closed");
    return;
  }
  // No timeout: a script may run for long, and a host that dies fails the call anyway.
  g_dbus_connection_call(connection_, nullptr, kHostObjectPath, kHostInterface, "Call",
                         g_variant_new("(s@a{sv})", method, args), G_VARIANT_TYPE("(bvss)"),
                         G_DBUS_CALL_FLAGS_NONE, G_MAXINT, nullptr, OnCallReply,
                         new Reply(std::move(reply)));
}

void HostProcess::Close() {
  if (exited_) return;
  if (connection_ != nullptr && created_) {
    g_dbus_connection_call(connection_, nullptr, kHostObjectPath, kHostInterface, "Call",
                           g_variant_new("(s@a{sv})", "close", EmptyDict()), nullptr,
                           G_DBUS_CALL_FLAGS_NONE, -1, nullptr, nullptr, nullptr);
  } else {
    g_subprocess_send_signal(process_, SIGTERM);
  }
  if (close_timeout_ == 0) {
    close_timeout_ = g_timeout_add_seconds_full(G_PRIORITY_DEFAULT, kCloseTimeoutSeconds,
                                                OnCloseTimeout, new Weak(shared_from_this()),
                                                [](gpointer data) { DeleteWeak(data); });
  }
}

void HostProcess::Fail(const char* error) {
  g_warning("[webkit_webview] %s", error);
  if (!exited_) g_subprocess_force_exit(process_);
  if (created_callback_) {
    auto created = std::move(created_callback_);
    created_callback_ = nullptr;
    created(error);
  }
}

void HostProcess::MaybeFinish() {
  // Exit and the end of the connection are reported independently; events the host sent before
  // exiting are only all delivered once the connection has ended.
  if (!exited_ || (connection_ != nullptr && !connection_closed_)) return;
  if (finished_) return;
  finished_ = true;
  if (close_timeout_ != 0) {
    g_source_remove(close_timeout_);
    close_timeout_ = 0;
  }
  if (!created_) {
    Fail("webkit_webview_host exited before creating the web view");
  } else if (!window_closed_) {
    window_closed_ = true;
    const bool clean = g_subprocess_get_if_exited(process_) &&
                       g_subprocess_get_exit_status(process_) == 0;
    if (!clean) {
      GVariantBuilder args;
      g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
      g_variant_builder_add(&args, "{sv}", "reason", g_variant_new_string("crashed"));
      SendTo(sink_, "onWebProcessTerminated", g_variant_builder_end(&args));
    }
    SendTo(sink_, "onWindowClose", EmptyDict());
  }
  auto gone = std::move(gone_);
  gone_ = nullptr;
  if (gone) gone();
}

void HostProcess::OnConnected(GObject*, GAsyncResult* result, gpointer user_data) {
  std::unique_ptr<Weak> weak(static_cast<Weak*>(user_data));
  g_autoptr(GError) error = nullptr;
  GDBusConnection* connection = g_dbus_connection_new_finish(result, &error);
  auto self = weak->lock();
  if (!self) {
    if (connection != nullptr) g_object_unref(connection);
    return;
  }
  if (connection == nullptr) {
    // The host may have died first; its exit reports that.
    if (!self->exited_) self->Fail(error->message);
    return;
  }
  self->connection_ = connection;
  self->closed_handler_ = g_signal_connect_data(
      connection, "closed", G_CALLBACK(OnConnectionClosed), new Weak(self), DeleteWeak,
      static_cast<GConnectFlags>(0));
  self->event_subscription_ = g_dbus_connection_signal_subscribe(
      connection, nullptr, kHostInterface, "Event", kHostObjectPath, nullptr,
      G_DBUS_SIGNAL_FLAGS_NONE, OnEvent, new Weak(self), [](gpointer data) { DeleteWeak(data); });
  g_dbus_connection_call(connection, nullptr, kHostObjectPath, kHostInterface, "Create",
                         g_variant_new("(@a{sv})", self->options_), nullptr,
                         G_DBUS_CALL_FLAGS_NONE, G_MAXINT, self->cancellable_, OnCreated,
                         new Weak(self));
}

void HostProcess::OnCreated(GObject* source, GAsyncResult* result, gpointer user_data) {
  std::unique_ptr<Weak> weak(static_cast<Weak*>(user_data));
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) value =
      g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
  auto self = weak->lock();
  if (!self) return;
  if (value == nullptr) {
    if (!self->exited_) self->Fail(error->message);
    return;
  }
  self->created_ = true;
  auto created = std::move(self->created_callback_);
  self->created_callback_ = nullptr;
  if (created) created(nullptr);
}

void HostProcess::OnExited(GObject*, GAsyncResult* result, gpointer user_data) {
  std::unique_ptr<Weak> weak(static_cast<Weak*>(user_data));
  auto self = weak->lock();
  if (!self) return;
  g_autoptr(GError) error = nullptr;
  g_subprocess_wait_finish(self->process_, result, &error);
  self->exited_ = true;
  self->MaybeFinish();
}

void HostProcess::OnConnectionClosed(GDBusConnection*, gboolean, GError*, gpointer user_data) {
  auto self = static_cast<Weak*>(user_data)->lock();
  if (!self) return;
  self->connection_closed_ = true;
  self->MaybeFinish();
}

void HostProcess::OnEvent(GDBusConnection*, const gchar*, const gchar*, const gchar*,
                          const gchar*, GVariant* parameters, gpointer user_data) {
  auto self = static_cast<Weak*>(user_data)->lock();
  if (!self || self->window_closed_) return;
  if (!g_variant_is_of_type(parameters, G_VARIANT_TYPE("(sa{sv})"))) return;
  const gchar* name = nullptr;
  g_autoptr(GVariant) args = nullptr;
  g_variant_get(parameters, "(&s@a{sv})", &name, &args);
  if (g_strcmp0(name, "onWindowClose") == 0) self->window_closed_ = true;
  self->sink_(name, args);
}

gboolean HostProcess::OnCloseTimeout(gpointer user_data) {
  auto self = static_cast<Weak*>(user_data)->lock();
  if (!self) return G_SOURCE_REMOVE;
  self->close_timeout_ = 0;
  if (!self->exited_) {
    g_warning("[webkit_webview] the webview host did not exit after closing; killing it");
    g_subprocess_force_exit(self->process_);
  }
  return G_SOURCE_REMOVE;
}

}  // namespace wkwv

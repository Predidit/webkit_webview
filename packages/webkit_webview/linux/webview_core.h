#ifndef WEBKIT_WEBVIEW_WEBVIEW_CORE_H_
#define WEBKIT_WEBVIEW_WEBVIEW_CORE_H_

#include <cairo.h>
#include <gtk/gtk.h>
#include <webkit2/webkit2.h>

#include <functional>
#include <map>
#include <memory>
#include <string>
#include <vector>

// A GTK window with one WebKit web view, without any Flutter dependency: the plugin runs it in
// the application process (windows and headless views) and webkit_webview_host runs it on a
// nested Wayland display (embedded views).
//
// Arguments, results and events are GVariants shaped like the Dart method channel's values:
// a{sv} dictionaries, strings, booleans, numbers, av lists, and null as an empty signature ("g"):
// they also cross D-Bus (to webkit_webview_host), which has no maybe type.

namespace wkwv {

// The null value (see above).
inline GVariant* NewNull() { return g_variant_new_signature(""); }

// Whether |value| is null: nullptr, an empty signature, or an empty maybe.
inline bool IsNull(GVariant* value) {
  if (value == nullptr) return true;
  if (g_variant_is_of_type(value, G_VARIANT_TYPE_SIGNATURE)) {
    return *g_variant_get_string(value, nullptr) == '\0';
  }
  return g_variant_is_of_type(value, G_VARIANT_TYPE_MAYBE) && g_variant_n_children(value) == 0;
}

enum class WindowKind {
  // A normal, visible top-level window.
  kWindow,
  // Never shown. The web view still renders and runs as if it were visible.
  kHeadless,
  // Shown undecorated on the display it is given (a nested compositor fills the view with it).
  kEmbedded,
};

struct UserScriptOptions {
  std::string source;
  bool at_document_start = false;
  bool for_all_frames = true;
};

struct WebviewOptions {
  WindowKind kind = WindowKind::kWindow;
  std::string title;
  int width = 1280;
  int height = 720;
  std::vector<UserScriptOptions> user_scripts;
  std::string proxy_url;  // empty: the system's proxy settings
  int autoplay = -1;      // a WebKitAutoplayPolicy, or -1 for WebKit's default
  bool muted = false;
  std::string user_agent;  // empty: WebKit's default user agent
  bool incognito = false;

  // Reads WebkitConfiguration.toMap() as sent by Dart.
  static WebviewOptions FromVariant(GVariant* dict);
};

// |args| is an a{sv} the callee only borrows.
using EventSink = std::function<void(const char* name, GVariant* args)>;
// Exactly one of |result| (nullptr for no value) or |error_code| is meaningful. Borrowed.
using Reply =
    std::function<void(GVariant* result, const char* error_code, const char* error_message)>;

class WebviewCore final {
 public:
  // |on_destroyed| runs when the window is destroyed (by Close() or by the user) and is expected
  // to delete this object; "onWindowClose" is sent through |sink| right after it.
  WebviewCore(const WebviewOptions& options, EventSink sink, std::function<void()> on_destroyed);
  ~WebviewCore();

  WebviewCore(const WebviewCore&) = delete;
  WebviewCore& operator=(const WebviewCore&) = delete;

  // Runs a method of the Dart WebkitWebview API on |args| (a{sv}). Returns false, without calling
  // |reply|, if |method| is unknown.
  bool Call(const std::string& method, GVariant* args, Reply reply);

  // Destroys the window from the main loop, which in turn runs |on_destroyed|.
  void Close();

 private:
  static void OnWindowDestroy(GtkWidget* widget, gpointer user_data);
  static void OnScriptMessage(WebKitUserContentManager* manager, WebKitJavascriptResult* result,
                              gpointer user_data);
  static GtkWidget* OnCreate(WebKitWebView* web_view, WebKitNavigationAction* action,
                             gpointer user_data);
  static void OnLoadChanged(WebKitWebView* web_view, WebKitLoadEvent event, gpointer user_data);
  static gboolean OnLoadFailed(WebKitWebView* web_view, WebKitLoadEvent event,
                               const gchar* failing_uri, GError* error, gpointer user_data);
  static void OnNotifyUri(WebKitWebView* web_view, GParamSpec* pspec, gpointer user_data);
  static void OnNotifyTitle(WebKitWebView* web_view, GParamSpec* pspec, gpointer user_data);
  static void OnNotifyProgress(WebKitWebView* web_view, GParamSpec* pspec, gpointer user_data);
  static void OnWebProcessTerminated(WebKitWebView* web_view,
                                     WebKitWebProcessTerminationReason reason,
                                     gpointer user_data);
  static gboolean OnDecidePolicy(WebKitWebView* web_view, WebKitPolicyDecision* decision,
                                 WebKitPolicyDecisionType type, gpointer user_data);
  static gboolean OnHeadlessFrame(gpointer user_data);

  void StartHeadless();
  void ScheduleHeadlessFrame(gint64 delay_ms);
  void AllocateHeadless();
  void PaintHeadless();
  void Navigate(const std::string& url);
  void LoadHtml(const std::string& html, const std::string& base_url);
  void AddScriptToExecuteOnDocumentCreated(const std::string& source);
  void SetApplicationNameForUserAgent(const std::string& name);
  void SetUserAgent(const std::string& user_agent);
  void SetNavigationRequestEnabled(bool enabled);
  void CompleteNavigationRequest(int64_t request_id, bool allow, bool use_default);
  void BeginNavigationChange(bool clear_approved = true);
  void ResolvePendingNavigationDecisions(bool clear_approved = true);
  void EmitUrlChanged(WebKitWebView* web_view);
  void EmitTitleChanged(WebKitWebView* web_view);
  void GetAllCookies(Reply reply);
  void ClearData(WebKitWebsiteDataTypes types, Reply reply);
  void EvaluateJavaScript(const std::string& source, Reply reply);
  void Send(const char* name, GVariant* args);

  // Runs |task| from the main loop unless this object is deleted first.
  void PostTask(std::function<void()> task);

  WindowKind kind_;
  int width_;
  int height_;
  EventSink sink_;
  std::function<void()> on_destroyed_;
  std::string default_user_agent_;

  GtkWidget* window_ = nullptr;
  GtkWidget* webview_ = nullptr;                          // strong reference
  WebKitUserContentManager* content_manager_ = nullptr;  // strong reference
  bool window_destroyed_ = false;

  struct PendingNavigation {
    WebKitPolicyDecision* decision = nullptr;
    bool is_new_window = false;
    uint64_t generation = 0;
    std::string url;
  };

  guint headless_frame_ = 0;
  cairo_surface_t* headless_target_ = nullptr;

  bool navigation_decision_enabled_ = false;
  uint64_t navigation_generation_ = 0;
  int64_t next_nav_request_id_ = 1;
  std::map<int64_t, PendingNavigation> pending_nav_decisions_;
  std::string approved_new_window_url_;
  std::string last_url_;
  std::string last_title_;

  std::shared_ptr<bool> alive_ = std::make_shared<bool>(true);
};

// Process-wide setup, before the first web view: lets WebKit keep playing muted videos that are
// not on screen, which pages expect of a visible document (see README).
void PrepareProcess();

// Clears all website data of the default web context.
void ClearWebsiteData();

// Clears the specified website data types of the default web context and invokes |reply| on
// completion.
void ClearDefaultWebsiteData(WebKitWebsiteDataTypes types, Reply reply);

}  // namespace wkwv

#endif  // WEBKIT_WEBVIEW_WEBVIEW_CORE_H_

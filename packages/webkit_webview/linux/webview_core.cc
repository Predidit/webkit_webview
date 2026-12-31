#include "webview_core.h"

#include <libsoup/soup.h>

#include <algorithm>
#include <utility>

// webkit_web_view_evaluate_javascript() replaced webkit_web_view_run_javascript() in 2.40.
#if WEBKIT_MAJOR_VERSION < 2 || (WEBKIT_MAJOR_VERSION == 2 && WEBKIT_MINOR_VERSION < 40)
#define WKWV_OLD_JAVASCRIPT_API
#endif

namespace wkwv {

namespace {

// Shortest paint interval of headless views. WebKit produces its next frame only after the previous
// one was painted, so this caps the requestAnimationFrame rate of pages that keep changing.
constexpr gint64 kHeadlessFrameIntervalMs = 33;

const char* NonNull(const char* value) { return value != nullptr ? value : ""; }

// Takes |value| and strips variant and maybe boxes. Returns nullptr for null.
GVariant* Unbox(GVariant* value) {
  while (value != nullptr) {
    if (IsNull(value)) {
      g_variant_unref(value);
      return nullptr;
    }
    GVariant* inner;
    if (g_variant_is_of_type(value, G_VARIANT_TYPE_VARIANT)) {
      inner = g_variant_get_variant(value);
    } else if (g_variant_is_of_type(value, G_VARIANT_TYPE_MAYBE)) {
      inner = g_variant_get_maybe(value);
    } else {
      break;
    }
    g_variant_unref(value);
    value = inner;
  }
  return value;
}

// The value of |key| in the a{sv} |dict|, unboxed; nullptr if missing or null.
GVariant* Lookup(GVariant* dict, const char* key) {
  if (dict == nullptr || !g_variant_is_of_type(dict, G_VARIANT_TYPE_VARDICT)) return nullptr;
  return Unbox(g_variant_lookup_value(dict, key, nullptr));
}

bool ToNumber(GVariant* value, double* out) {
  const GVariantType* type = g_variant_get_type(value);
  if (g_variant_type_equal(type, G_VARIANT_TYPE_INT64)) {
    *out = static_cast<double>(g_variant_get_int64(value));
  } else if (g_variant_type_equal(type, G_VARIANT_TYPE_INT32)) {
    *out = g_variant_get_int32(value);
  } else if (g_variant_type_equal(type, G_VARIANT_TYPE_UINT32)) {
    *out = g_variant_get_uint32(value);
  } else if (g_variant_type_equal(type, G_VARIANT_TYPE_DOUBLE)) {
    *out = g_variant_get_double(value);
  } else {
    return false;
  }
  return true;
}

std::string LookupString(GVariant* dict, const char* key) {
  g_autoptr(GVariant) value = Lookup(dict, key);
  if (value == nullptr || !g_variant_is_of_type(value, G_VARIANT_TYPE_STRING)) return {};
  return g_variant_get_string(value, nullptr);
}

int64_t LookupInt(GVariant* dict, const char* key, int64_t fallback) {
  g_autoptr(GVariant) value = Lookup(dict, key);
  double number;
  if (value == nullptr || !ToNumber(value, &number)) return fallback;
  return static_cast<int64_t>(number);
}

bool LookupBool(GVariant* dict, const char* key, bool fallback) {
  g_autoptr(GVariant) value = Lookup(dict, key);
  if (value == nullptr || !g_variant_is_of_type(value, G_VARIANT_TYPE_BOOLEAN)) return fallback;
  return g_variant_get_boolean(value);
}

GVariant* EmptyDict() { return g_variant_new_array(G_VARIANT_TYPE("{sv}"), nullptr, 0); }

GVariant* CookieToVariant(SoupCookie* cookie) {
  GVariantBuilder builder;
  g_variant_builder_init(&builder, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&builder, "{sv}", "name",
                        g_variant_new_string(NonNull(soup_cookie_get_name(cookie))));
  g_variant_builder_add(&builder, "{sv}", "value",
                        g_variant_new_string(NonNull(soup_cookie_get_value(cookie))));
  g_variant_builder_add(&builder, "{sv}", "domain",
                        g_variant_new_string(NonNull(soup_cookie_get_domain(cookie))));
  g_variant_builder_add(&builder, "{sv}", "path",
                        g_variant_new_string(NonNull(soup_cookie_get_path(cookie))));
  // Session cookies have no expiry date; the key is then left out (null in Dart).
  auto* expires = soup_cookie_get_expires(cookie);
  if (expires != nullptr) {
#if SOUP_CHECK_VERSION(3, 0, 0)
    const double seconds = static_cast<double>(g_date_time_to_unix(expires));
#else
    const double seconds = static_cast<double>(soup_date_to_time_t(expires));
#endif
    g_variant_builder_add(&builder, "{sv}", "expires", g_variant_new_double(seconds));
  }
  g_variant_builder_add(&builder, "{sv}", "httpOnly",
                        g_variant_new_boolean(soup_cookie_get_http_only(cookie)));
  g_variant_builder_add(&builder, "{sv}", "secure",
                        g_variant_new_boolean(soup_cookie_get_secure(cookie)));
  g_variant_builder_add(&builder, "{sv}", "sessionOnly", g_variant_new_boolean(expires == nullptr));
  return g_variant_builder_end(&builder);
}

// Calls |reply| with |result| (may be floating or nullptr), keeping it alive for the call.
void Respond(const Reply& reply, GVariant* result) {
  if (result != nullptr) g_variant_ref_sink(result);
  reply(result, nullptr, nullptr);
  if (result != nullptr) g_variant_unref(result);
}

void OnCookiesFinished(GObject* source, GAsyncResult* result, gpointer user_data) {
  std::unique_ptr<Reply> reply(static_cast<Reply*>(user_data));
  g_autoptr(GError) error = nullptr;
  GList* cookies =
      webkit_cookie_manager_get_cookies_finish(WEBKIT_COOKIE_MANAGER(source), result, &error);
  if (error != nullptr) g_warning("[webkit_webview] failed to get cookies: %s", error->message);
  GVariantBuilder list;
  g_variant_builder_init(&list, G_VARIANT_TYPE("av"));
  for (GList* l = cookies; l != nullptr; l = l->next) {
    g_variant_builder_add(&list, "v", CookieToVariant(static_cast<SoupCookie*>(l->data)));
  }
  g_list_free_full(cookies, reinterpret_cast<GDestroyNotify>(soup_cookie_free));
  Respond(*reply, g_variant_builder_end(&list));
}

void OnJavaScriptFinished(GObject* object, GAsyncResult* result, gpointer user_data) {
  std::unique_ptr<Reply> reply(static_cast<Reply*>(user_data));
  g_autoptr(GError) error = nullptr;
#ifdef WKWV_OLD_JAVASCRIPT_API
  WebKitJavascriptResult* js_result =
      webkit_web_view_run_javascript_finish(WEBKIT_WEB_VIEW(object), result, &error);
  JSCValue* value = js_result != nullptr ? webkit_javascript_result_get_js_value(js_result) : nullptr;
#else
  JSCValue* value =
      webkit_web_view_evaluate_javascript_finish(WEBKIT_WEB_VIEW(object), result, &error);
#endif
  if (value == nullptr) {
    (*reply)(nullptr, "failed to evaluate javascript.",
             error != nullptr ? error->message : "unknown error");
  } else {
    // The result is JSON; undefined (and functions) have none and give null.
    g_autofree gchar* json = jsc_value_to_json(value, 0);
    Respond(*reply, json != nullptr ? g_variant_new_string(json) : nullptr);
  }
#ifdef WKWV_OLD_JAVASCRIPT_API
  if (js_result != nullptr) webkit_javascript_result_unref(js_result);
#else
  if (value != nullptr) g_object_unref(value);
#endif
}

// Returning TRUE marks the failure as handled, which keeps WebKit from replacing the page with
// its TLS error page. The load is still aborted: certificate errors are not ignored.
gboolean OnLoadFailedWithTlsErrors(WebKitWebView*, char*, GTlsCertificate*, GTlsCertificateFlags,
                                   gpointer) {
  return TRUE;
}

}  // namespace

WebviewOptions WebviewOptions::FromVariant(GVariant* dict) {
  WebviewOptions options;
  options.title = LookupString(dict, "title");
  options.width = static_cast<int>(LookupInt(dict, "windowWidth", options.width));
  options.height = static_cast<int>(LookupInt(dict, "windowHeight", options.height));
  if (LookupBool(dict, "headless", false)) options.kind = WindowKind::kHeadless;

  g_autoptr(GVariant) scripts = Lookup(dict, "userScripts");
  if (scripts != nullptr && g_variant_is_container(scripts)) {
    const gsize count = g_variant_n_children(scripts);
    for (gsize i = 0; i < count; ++i) {
      g_autoptr(GVariant) script = Unbox(g_variant_get_child_value(scripts, i));
      if (script == nullptr) continue;
      UserScriptOptions entry;
      entry.source = LookupString(script, "source");
      entry.at_document_start = LookupInt(script, "injectionTime", 1) == 0;
      entry.for_all_frames = LookupBool(script, "forAllFrames", true);
      options.user_scripts.push_back(std::move(entry));
    }
  }

  g_autoptr(GVariant) proxy = Lookup(dict, "proxy");
  if (proxy != nullptr) {
    const std::string host = LookupString(proxy, "host");
    const int64_t port = LookupInt(proxy, "port", 0);
    if (!host.empty()) {
      g_autofree gchar* url = g_strdup_printf("http://%s:%" G_GINT64_FORMAT, host.c_str(), port);
      options.proxy_url = url;
    }
  }

  const std::string autoplay = LookupString(dict, "autoplayPolicy");
  if (autoplay == "allow") {
    options.autoplay = WEBKIT_AUTOPLAY_ALLOW;
  } else if (autoplay == "allowWithoutSound") {
    options.autoplay = WEBKIT_AUTOPLAY_ALLOW_WITHOUT_SOUND;
  } else if (autoplay == "deny") {
    options.autoplay = WEBKIT_AUTOPLAY_DENY;
  }
  options.muted = LookupBool(dict, "muted", false);
  options.user_agent = LookupString(dict, "userAgent");
  options.incognito = LookupBool(dict, "incognito", false);
  return options;
}

WebviewCore::WebviewCore(const WebviewOptions& options, EventSink sink,
                         std::function<void()> on_destroyed)
    : kind_(options.kind),
      width_(std::max(options.width, 1)),
      height_(std::max(options.height, 1)),
      sink_(std::move(sink)),
      on_destroyed_(std::move(on_destroyed)) {
  window_ = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  g_signal_connect(window_, "destroy", G_CALLBACK(OnWindowDestroy), this);
  gtk_window_set_title(GTK_WINDOW(window_), options.title.c_str());
  gtk_window_set_default_size(GTK_WINDOW(window_), width_, height_);
  if (kind_ == WindowKind::kWindow) {
    gtk_window_set_position(GTK_WINDOW(window_), GTK_WIN_POS_CENTER);
  } else if (kind_ == WindowKind::kEmbedded) {
    gtk_window_set_decorated(GTK_WINDOW(window_), FALSE);
  }

  content_manager_ = webkit_user_content_manager_new();
  for (const auto& script : options.user_scripts) {
    WebKitUserScript* user_script = webkit_user_script_new(
        script.source.c_str(),
        script.for_all_frames ? WEBKIT_USER_CONTENT_INJECT_ALL_FRAMES
                              : WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
        script.at_document_start ? WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START
                                 : WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_END,
        nullptr, nullptr);
    webkit_user_content_manager_add_script(content_manager_, user_script);
    webkit_user_script_unref(user_script);
  }
  // Receives window.webkit.messageHandlers.msgToNative.postMessage(value).
  g_signal_connect(content_manager_, "script-message-received::msgToNative",
                   G_CALLBACK(OnScriptMessage), this);
  webkit_user_content_manager_register_script_message_handler(content_manager_, "msgToNative");

  // Non-incognito webviews share the process's default web context (and its proxy); incognito
  // webviews get an ephemeral context whose cookies, cache, and storage stay in memory only.
  g_autoptr(WebKitWebContext) ephemeral_context =
      options.incognito ? webkit_web_context_new_ephemeral() : nullptr;
  WebKitWebContext* context =
      ephemeral_context != nullptr ? ephemeral_context : webkit_web_context_get_default();
  WebKitWebsiteDataManager* data_manager = webkit_web_context_get_website_data_manager(context);
  if (!options.proxy_url.empty()) {
    WebKitNetworkProxySettings* proxy =
        webkit_network_proxy_settings_new(options.proxy_url.c_str(), nullptr);
    webkit_website_data_manager_set_network_proxy_settings(data_manager,
                                                           WEBKIT_NETWORK_PROXY_MODE_CUSTOM, proxy);
    webkit_network_proxy_settings_free(proxy);
  } else {
    webkit_website_data_manager_set_network_proxy_settings(
        data_manager, WEBKIT_NETWORK_PROXY_MODE_DEFAULT, nullptr);
  }

  WebKitWebsitePolicies* policies =
      options.autoplay >= 0
          ? webkit_website_policies_new_with_policies("autoplay", options.autoplay, nullptr)
          : webkit_website_policies_new();
  webview_ = GTK_WIDGET(g_object_ref_sink(g_object_new(
      WEBKIT_TYPE_WEB_VIEW, "web-context", context, "user-content-manager", content_manager_,
      "website-policies", policies, nullptr)));
  g_object_unref(policies);
  g_signal_connect(webview_, "load-failed-with-tls-errors", G_CALLBACK(OnLoadFailedWithTlsErrors),
                   nullptr);
  g_signal_connect(webview_, "web-process-terminated", G_CALLBACK(OnWebProcessTerminated), this);
  g_signal_connect(webview_, "create", G_CALLBACK(OnCreate), this);
  g_signal_connect(webview_, "load-changed", G_CALLBACK(OnLoadChanged), this);
  g_signal_connect(webview_, "load-failed", G_CALLBACK(OnLoadFailed), this);
  g_signal_connect(webview_, "notify::uri", G_CALLBACK(OnNotifyUri), this);
  g_signal_connect(webview_, "notify::title", G_CALLBACK(OnNotifyTitle), this);
  g_signal_connect(webview_, "notify::estimated-load-progress", G_CALLBACK(OnNotifyProgress), this);
  g_signal_connect(webview_, "decide-policy", G_CALLBACK(OnDecidePolicy), this);

  WebKitSettings* settings = webkit_web_view_get_settings(WEBKIT_WEB_VIEW(webview_));
  webkit_settings_set_javascript_can_open_windows_automatically(settings, TRUE);
  if (options.autoplay == WEBKIT_AUTOPLAY_ALLOW) {
    // Otherwise play() from a script still needs a user gesture.
    webkit_settings_set_media_playback_requires_user_gesture(settings, FALSE);
  }
  default_user_agent_ = NonNull(webkit_settings_get_user_agent(settings));
  if (!options.user_agent.empty()) {
    webkit_settings_set_user_agent(settings, options.user_agent.c_str());
  }
  if (options.muted) webkit_web_view_set_is_muted(WEBKIT_WEB_VIEW(webview_), TRUE);
  gtk_container_add(GTK_CONTAINER(window_), webview_);

  if (kind_ == WindowKind::kHeadless) {
    StartHeadless();
  } else {
    gtk_widget_show_all(window_);
    gtk_widget_grab_focus(webview_);
  }
}

WebviewCore::~WebviewCore() {
  // Queued tasks must not run against a dead object.
  *alive_ = false;
  if (headless_frame_ != 0) g_source_remove(headless_frame_);
  if (headless_target_ != nullptr) cairo_surface_destroy(headless_target_);

  // No signal may reach this object from now on.
  g_signal_handlers_disconnect_by_data(content_manager_, this);
  g_signal_handlers_disconnect_by_data(webview_, this);
  g_signal_handlers_disconnect_by_data(window_, this);
  ResolvePendingNavigationDecisions();
  if (!window_destroyed_) gtk_widget_destroy(window_);
  g_object_unref(webview_);
  g_object_unref(content_manager_);
}

// A window that is never shown keeps its page hidden: WebKit stops rendering, never runs
// requestAnimationFrame or IntersectionObserver callbacks, throttles timers and refuses to start
// media, so lazily initialised players never load. Instead, realize the window without showing
// it and map the web view inside it: WebKit then treats the page as visible and in a window.
// Painting the view into a 1x1 surface every frame lets its compositor go on to the next frame.
void WebviewCore::StartHeadless() {
  gtk_widget_realize(window_);
  gtk_widget_show(webview_);
  AllocateHeadless();
  gtk_widget_map(webview_);
  headless_target_ = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 1, 1);
  ScheduleHeadlessFrame(kHeadlessFrameIntervalMs);
}

void WebviewCore::ScheduleHeadlessFrame(gint64 delay_ms) {
  // WebKit handles messages from its processes at a priority of 100. At the default priority (0),
  // slow paints could starve them, and loads and scripts would never finish.
  headless_frame_ = g_timeout_add_full(G_PRIORITY_DEFAULT_IDLE, static_cast<guint>(delay_ms),
                                       OnHeadlessFrame, this, nullptr);
}

void WebviewCore::AllocateHeadless() {
  // An unmapped toplevel gets no configure events, so it is sized here (a no-op when unchanged).
  GtkRequisition minimum;
  gtk_widget_get_preferred_size(window_, &minimum, nullptr);
  GtkAllocation allocation = {0, 0, std::max(width_, minimum.width),
                              std::max(height_, minimum.height)};
  gtk_widget_size_allocate(window_, &allocation);
}

gboolean WebviewCore::OnHeadlessFrame(gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  const gint64 start = g_get_monotonic_time();
  self->AllocateHeadless();
  self->PaintHeadless();
  // Painting reads the whole frame back from the GPU. Pause for at least as long as that took, to
  // leave the GTK thread half of its time on slow machines.
  const gint64 spent_ms = (g_get_monotonic_time() - start) / 1000;
  self->ScheduleHeadlessFrame(std::max(kHeadlessFrameIntervalMs - spent_ms, spent_ms));
  return G_SOURCE_REMOVE;
}

void WebviewCore::PaintHeadless() {
  // While a navigation has no main resource yet, WebKitGTK before 2.54 waits up to 500 ms for the
  // web process on each draw, which blocks the GTK thread and starves that very navigation. Skip
  // painting until then. A finished load without a main resource (about:blank) is still painted,
  // or the page would stop producing frames.
  WebKitWebView* web_view = WEBKIT_WEB_VIEW(webview_);
  if (webkit_web_view_is_loading(web_view) &&
      webkit_web_view_get_main_resource(web_view) == nullptr) {
    return;
  }
  cairo_t* cr = cairo_create(headless_target_);
  cairo_rectangle(cr, 0, 0, 1, 1);
  cairo_clip(cr);
  gtk_widget_draw(webview_, cr);
  cairo_destroy(cr);
}

void WebviewCore::PostTask(std::function<void()> task) {
  using Task = std::function<void()>;
  std::weak_ptr<bool> weak_alive = alive_;
  auto* guarded = new Task([weak_alive, task = std::move(task)]() {
    // Holding the lock keeps the flag valid even if the task deletes this object (Close()).
    auto alive = weak_alive.lock();
    if (alive && *alive) task();
  });
  // Not the idle priority: a busy main loop could postpone navigation or closing indefinitely.
  g_idle_add_full(
      G_PRIORITY_DEFAULT,
      [](gpointer data) -> gboolean {
        (*static_cast<Task*>(data))();
        return G_SOURCE_REMOVE;
      },
      guarded, [](gpointer data) { delete static_cast<Task*>(data); });
}

void WebviewCore::Send(const char* name, GVariant* args) {
  g_variant_ref_sink(args);
  sink_(name, args);
  g_variant_unref(args);
}

bool WebviewCore::Call(const std::string& method, GVariant* args, Reply reply) {
  if (method == "launch") {
    Navigate(LookupString(args, "url"));
  } else if (method == "loadHtml") {
    LoadHtml(LookupString(args, "html"), LookupString(args, "baseUrl"));
  } else if (method == "addScriptToExecuteOnDocumentCreated") {
    AddScriptToExecuteOnDocumentCreated(LookupString(args, "javaScript"));
  } else if (method == "setApplicationNameForUserAgent") {
    SetApplicationNameForUserAgent(LookupString(args, "applicationName"));
  } else if (method == "setUserAgent") {
    SetUserAgent(LookupString(args, "userAgent"));
  } else if (method == "setNavigationRequestEnabled") {
    SetNavigationRequestEnabled(LookupBool(args, "enabled", false));
  } else if (method == "completeNavigationRequest") {
    CompleteNavigationRequest(LookupInt(args, "requestId", -1), LookupBool(args, "allow", false),
                              LookupBool(args, "useDefault", false));
  } else if (method == "back") {
    PostTask([this]() {
      WebKitWebView* web_view = WEBKIT_WEB_VIEW(webview_);
      if (!webkit_web_view_can_go_back(web_view)) return;
      BeginNavigationChange();
      webkit_web_view_go_back(web_view);
    });
  } else if (method == "forward") {
    PostTask([this]() {
      WebKitWebView* web_view = WEBKIT_WEB_VIEW(webview_);
      if (!webkit_web_view_can_go_forward(web_view)) return;
      BeginNavigationChange();
      webkit_web_view_go_forward(web_view);
    });
  } else if (method == "reload") {
    PostTask([this]() {
      BeginNavigationChange();
      webkit_web_view_reload(WEBKIT_WEB_VIEW(webview_));
    });
  } else if (method == "stop") {
    PostTask([this]() {
      BeginNavigationChange();
      webkit_web_view_stop_loading(WEBKIT_WEB_VIEW(webview_));
    });
  } else if (method == "close") {
    Close();
  } else if (method == "getAllCookies") {
    GetAllCookies(std::move(reply));
    return true;
  } else if (method == "clearCookies") {
    ClearData(WEBKIT_WEBSITE_DATA_COOKIES, std::move(reply));
    return true;
  } else if (method == "clearWebsiteData") {
    ClearData(WEBKIT_WEBSITE_DATA_ALL, std::move(reply));
    return true;
  } else if (method == "evaluateJavaScript") {
    EvaluateJavaScript(LookupString(args, "javaScriptString"), std::move(reply));
    return true;
  } else {
    return false;
  }
  reply(nullptr, nullptr, nullptr);
  return true;
}

void WebviewCore::Close() {
  PostTask([this]() {
    // Emits "destroy", which deletes this object and reports the close.
    if (!window_destroyed_) gtk_widget_destroy(window_);
  });
}

void WebviewCore::Navigate(const std::string& url) {
  PostTask([this, url]() {
    BeginNavigationChange();
    webkit_web_view_load_uri(WEBKIT_WEB_VIEW(webview_), url.c_str());
  });
}

void WebviewCore::LoadHtml(const std::string& html, const std::string& base_url) {
  PostTask([this, html, base_url]() {
    BeginNavigationChange();
    webkit_web_view_load_html(WEBKIT_WEB_VIEW(webview_), html.c_str(),
                              base_url.empty() ? nullptr : base_url.c_str());
  });
}

void WebviewCore::AddScriptToExecuteOnDocumentCreated(const std::string& source) {
  PostTask([this, source]() {
    WebKitUserScript* script = webkit_user_script_new(
        source.c_str(), WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
        WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START, nullptr, nullptr);
    webkit_user_content_manager_add_script(content_manager_, script);
    webkit_user_script_unref(script);
  });
}

void WebviewCore::SetApplicationNameForUserAgent(const std::string& name) {
  WebKitSettings* settings = webkit_web_view_get_settings(WEBKIT_WEB_VIEW(webview_));
  webkit_settings_set_user_agent(settings, (default_user_agent_ + name).c_str());
}

void WebviewCore::SetUserAgent(const std::string& user_agent) {
  WebKitSettings* settings = webkit_web_view_get_settings(WEBKIT_WEB_VIEW(webview_));
  webkit_settings_set_user_agent(settings, user_agent.empty() ? nullptr : user_agent.c_str());
}

void WebviewCore::SetNavigationRequestEnabled(bool enabled) {
  PostTask([this, enabled]() {
    navigation_decision_enabled_ = enabled;
    if (!enabled) approved_new_window_url_.clear();
  });
}

void WebviewCore::CompleteNavigationRequest(int64_t request_id, bool allow, bool use_default) {
  PostTask([this, request_id, allow, use_default]() {
    auto it = pending_nav_decisions_.find(request_id);
    if (it == pending_nav_decisions_.end()) return;
    PendingNavigation pending = std::move(it->second);
    pending_nav_decisions_.erase(it);
    g_autoptr(WebKitPolicyDecision) decision = pending.decision;
    if (use_default) {
      webkit_policy_decision_use(decision);
      return;
    }
    if (!allow) {
      webkit_policy_decision_ignore(decision);
      return;
    }
    if (pending.is_new_window) {
      // Ignore the new-window decision so OnCreate neither drops script-initiated popups nor
      // triggers a second policy check for the same URL.
      webkit_policy_decision_ignore(decision);
      if (pending.generation != navigation_generation_) return;
      BeginNavigationChange();
      approved_new_window_url_ = std::move(pending.url);
      webkit_web_view_load_uri(WEBKIT_WEB_VIEW(webview_), approved_new_window_url_.c_str());
      return;
    }
    webkit_policy_decision_use(decision);
  });
}

void WebviewCore::BeginNavigationChange(bool clear_approved) {
  ++navigation_generation_;
  ResolvePendingNavigationDecisions(clear_approved);
}

void WebviewCore::ResolvePendingNavigationDecisions(bool clear_approved) {
  std::map<int64_t, PendingNavigation> pending = std::move(pending_nav_decisions_);
  pending_nav_decisions_.clear();
  if (clear_approved) approved_new_window_url_.clear();
  for (auto& item : pending) {
    g_autoptr(WebKitPolicyDecision) decision = item.second.decision;
    webkit_policy_decision_ignore(decision);
  }
}

void WebviewCore::GetAllCookies(Reply reply) {
  const gchar* uri = webkit_web_view_get_uri(WEBKIT_WEB_VIEW(webview_));
  if (uri == nullptr || *uri == '\0') {
    // Nothing has been loaded yet, so there is no page to get cookies for.
    Respond(reply, g_variant_new_array(G_VARIANT_TYPE_VARIANT, nullptr, 0));
    return;
  }
  WebKitCookieManager* manager =
      webkit_web_context_get_cookie_manager(webkit_web_view_get_context(WEBKIT_WEB_VIEW(webview_)));
  // Answered from the callback: a nested main loop here would re-enter Flutter.
  webkit_cookie_manager_get_cookies(manager, uri, nullptr, OnCookiesFinished,
                                    new Reply(std::move(reply)));
}

void WebviewCore::EvaluateJavaScript(const std::string& source, Reply reply) {
#ifdef WKWV_OLD_JAVASCRIPT_API
  webkit_web_view_run_javascript(WEBKIT_WEB_VIEW(webview_), source.c_str(), nullptr,
                                 OnJavaScriptFinished, new Reply(std::move(reply)));
#else
  webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(webview_), source.c_str(), -1, nullptr,
                                      nullptr, nullptr, OnJavaScriptFinished,
                                      new Reply(std::move(reply)));
#endif
}

void WebviewCore::OnWindowDestroy(GtkWidget*, gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  self->window_destroyed_ = true;
  // |on_destroyed| deletes |self|: keep what is needed afterwards in locals.
  EventSink sink = self->sink_;
  auto on_destroyed = std::move(self->on_destroyed_);
  if (on_destroyed) on_destroyed();
  GVariant* args = g_variant_ref_sink(EmptyDict());
  sink("onWindowClose", args);
  g_variant_unref(args);
}

void WebviewCore::OnScriptMessage(WebKitUserContentManager*, WebKitJavascriptResult* result,
                                  gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  JSCValue* value = webkit_javascript_result_get_js_value(result);
  if (!jsc_value_is_string(value)) return;
  g_autofree gchar* message = jsc_value_to_string(value);
  GVariantBuilder args;
  g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&args, "{sv}", "message", g_variant_new_string(NonNull(message)));
  self->Send("onJavascriptWebMessageReceived", g_variant_builder_end(&args));
}

// Handles window.open() and target="_blank" links.
//
// "create" must return a new web view related to |web_view|, or null; returning |web_view|
// itself corrupts the page. With one view per window, the url is opened in this view instead.
GtkWidget* WebviewCore::OnCreate(WebKitWebView*, WebKitNavigationAction* action,
                                 gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  // Popups opened without user interaction (mostly ads) are dropped.
  if (!webkit_navigation_action_is_user_gesture(action)) return nullptr;
  WebKitURIRequest* request = webkit_navigation_action_get_request(action);
  const gchar* uri = request != nullptr ? webkit_uri_request_get_uri(request) : nullptr;
  if (uri != nullptr && *uri != '\0' && g_strcmp0(uri, "about:blank") != 0) {
    // Deferred, so the load does not start while WebKit is still emitting this signal.
    self->Navigate(uri);
  }
  return nullptr;
}

void WebviewCore::OnLoadChanged(WebKitWebView* web_view, WebKitLoadEvent event,
                                gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  GVariantBuilder args;
  g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&args, "{sv}", "canGoBack",
                        g_variant_new_boolean(webkit_web_view_can_go_back(web_view)));
  g_variant_builder_add(&args, "{sv}", "canGoForward",
                        g_variant_new_boolean(webkit_web_view_can_go_forward(web_view)));
  self->Send("onHistoryChanged", g_variant_builder_end(&args));
  self->EmitUrlChanged(web_view);
  if (event == WEBKIT_LOAD_STARTED) {
    self->Send("onNavigationStarted", EmptyDict());
  } else if (event == WEBKIT_LOAD_COMMITTED) {
    const char* uri = webkit_web_view_get_uri(web_view);
    const bool matches_approved = !self->approved_new_window_url_.empty() &&
                                  g_strcmp0(uri, self->approved_new_window_url_.c_str()) == 0;
    self->BeginNavigationChange(matches_approved);
  } else if (event == WEBKIT_LOAD_FINISHED) {
    self->Send("onNavigationCompleted", EmptyDict());
  }
}

void WebviewCore::EmitUrlChanged(WebKitWebView* web_view) {
  const gchar* uri = webkit_web_view_get_uri(web_view);
  if (uri == nullptr || *uri == '\0' || last_url_ == uri) return;
  last_url_ = uri;
  GVariantBuilder args;
  g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&args, "{sv}", "url", g_variant_new_string(uri));
  Send("onUrlChanged", g_variant_builder_end(&args));
}

void WebviewCore::EmitTitleChanged(WebKitWebView* web_view) {
  const std::string title = NonNull(webkit_web_view_get_title(web_view));
  if (last_title_ == title) return;
  last_title_ = title;
  GVariantBuilder args;
  g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&args, "{sv}", "title", g_variant_new_string(title.c_str()));
  Send("onTitleChanged", g_variant_builder_end(&args));
}

void WebviewCore::OnNotifyUri(WebKitWebView* web_view, GParamSpec*, gpointer user_data) {
  static_cast<WebviewCore*>(user_data)->EmitUrlChanged(web_view);
}

void WebviewCore::OnNotifyTitle(WebKitWebView* web_view, GParamSpec*, gpointer user_data) {
  static_cast<WebviewCore*>(user_data)->EmitTitleChanged(web_view);
}

void WebviewCore::OnNotifyProgress(WebKitWebView* web_view, GParamSpec*, gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  GVariantBuilder args;
  g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(
      &args, "{sv}", "progress",
      g_variant_new_double(webkit_web_view_get_estimated_load_progress(web_view)));
  self->Send("onProgressChanged", g_variant_builder_end(&args));
}

gboolean WebviewCore::OnLoadFailed(WebKitWebView*, WebKitLoadEvent, const gchar* failing_uri,
                                   GError*, gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  if (!self->approved_new_window_url_.empty() &&
      g_strcmp0(failing_uri, self->approved_new_window_url_.c_str()) == 0) {
    self->approved_new_window_url_.clear();
  }
  return FALSE;
}

// The web process is separate: when it dies the page is gone and no load or script message event
// follows. Reporting it lets callers waiting on the page fail instead of hanging.
void WebviewCore::OnWebProcessTerminated(WebKitWebView* web_view,
                                         WebKitWebProcessTerminationReason reason,
                                         gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  const char* text = "other";
  if (reason == WEBKIT_WEB_PROCESS_CRASHED) {
    text = "crashed";
  } else if (reason == WEBKIT_WEB_PROCESS_EXCEEDED_MEMORY_LIMIT) {
    text = "exceededMemoryLimit";
  }
  g_warning("[webkit_webview] web process terminated (%s), uri: %s", text,
            NonNull(webkit_web_view_get_uri(web_view)));
  self->ResolvePendingNavigationDecisions();
  GVariantBuilder args;
  g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&args, "{sv}", "reason", g_variant_new_string(text));
  self->Send("onWebProcessTerminated", g_variant_builder_end(&args));
}

// Reports navigations, and holds the policy decision when Dart registered a decision callback.
gboolean WebviewCore::OnDecidePolicy(WebKitWebView*, WebKitPolicyDecision* decision,
                                     WebKitPolicyDecisionType type, gpointer user_data) {
  auto* self = static_cast<WebviewCore*>(user_data);
  if (type != WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION &&
      type != WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
    return FALSE;
  }
  WebKitNavigationAction* action = webkit_navigation_policy_decision_get_navigation_action(
      WEBKIT_NAVIGATION_POLICY_DECISION(decision));
  WebKitURIRequest* request = webkit_navigation_action_get_request(action);
  const char* url = NonNull(request != nullptr ? webkit_uri_request_get_uri(request) : nullptr);
  if (type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) {
    GVariantBuilder args;
    g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&args, "{sv}", "url", g_variant_new_string(url));
    self->Send("onUrlRequested", g_variant_builder_end(&args));
    if (!self->approved_new_window_url_.empty() && url == self->approved_new_window_url_ &&
        webkit_navigation_action_get_navigation_type(action) == WEBKIT_NAVIGATION_TYPE_OTHER &&
        !webkit_navigation_action_is_redirect(action) &&
        !webkit_navigation_action_is_user_gesture(action)) {
      self->approved_new_window_url_.clear();
      return FALSE;
    }
  }
  if (!self->navigation_decision_enabled_) return FALSE;
  const bool is_new_window = type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION;
  if (is_new_window && (*url == '\0' || g_strcmp0(url, "about:blank") == 0)) return FALSE;

  const int64_t request_id = self->next_nav_request_id_++;
  PendingNavigation pending;
  pending.decision = WEBKIT_POLICY_DECISION(g_object_ref(decision));
  pending.is_new_window = is_new_window;
  pending.generation = self->navigation_generation_;
  pending.url = url;
  self->pending_nav_decisions_[request_id] = std::move(pending);

  GVariantBuilder args;
  g_variant_builder_init(&args, G_VARIANT_TYPE_VARDICT);
  g_variant_builder_add(&args, "{sv}", "requestId", g_variant_new_int64(request_id));
  g_variant_builder_add(&args, "{sv}", "url", g_variant_new_string(url));
  g_variant_builder_add(&args, "{sv}", "isUserGesture",
                        g_variant_new_boolean(webkit_navigation_action_is_user_gesture(action)));
  g_variant_builder_add(&args, "{sv}", "isNewWindow", g_variant_new_boolean(is_new_window));
  self->Send("onNavigationRequest", g_variant_builder_end(&args));
  return TRUE;
}

void PrepareProcess() {
  // WebKit suspends muted videos outside the viewport (hidden, display:none or scrolled away).
  // Pages that are only read by scripts still expect them to load and play. Read by the web
  // processes, which inherit the environment.
  g_setenv("WEBKIT_GST_ALLOW_PLAYBACK_OF_INVISIBLE_VIDEOS", "1", FALSE);
}

struct ClearDataContext {
  Reply reply;
  GObject* keep_alive = nullptr;  // optional temporary web view released on completion
};

void OnClearDataFinished(GObject* source, GAsyncResult* result, gpointer user_data) {
  std::unique_ptr<ClearDataContext> context(static_cast<ClearDataContext*>(user_data));
  g_autoptr(GError) error = nullptr;
  const gboolean ok = webkit_website_data_manager_clear_finish(
      WEBKIT_WEBSITE_DATA_MANAGER(source), result, &error);
  if (context->keep_alive != nullptr) g_object_unref(context->keep_alive);
  if (!ok) {
    const char* message = error != nullptr ? error->message : "unknown error";
    if (context->reply) {
      context->reply(nullptr, "clear_failed", message);
    } else {
      g_warning("[webkit_webview] failed to clear website data: %s", message);
    }
    return;
  }
  if (context->reply) context->reply(nullptr, nullptr, nullptr);
}

void WebviewCore::ClearData(WebKitWebsiteDataTypes types, Reply reply) {
  WebKitWebContext* context = webkit_web_view_get_context(WEBKIT_WEB_VIEW(webview_));
  WebKitWebsiteDataManager* data_manager = webkit_web_context_get_website_data_manager(context);
  webkit_website_data_manager_clear(data_manager, types, 0, nullptr, OnClearDataFinished,
                                    new ClearDataContext{std::move(reply), nullptr});
}

void ClearDefaultWebsiteData(WebKitWebsiteDataTypes types, Reply reply) {
  // Clearing the data manager before any web view exists crashes WebKit, so create one first and
  // release it once the clear has finished.
  GtkWidget* web_view = GTK_WIDGET(g_object_ref_sink(webkit_web_view_new()));
  WebKitWebContext* context = webkit_web_view_get_context(WEBKIT_WEB_VIEW(web_view));
  WebKitWebsiteDataManager* data_manager = webkit_web_context_get_website_data_manager(context);
  webkit_website_data_manager_clear(data_manager, types, 0, nullptr, OnClearDataFinished,
                                    new ClearDataContext{std::move(reply), G_OBJECT(web_view)});
}

void ClearWebsiteData() { ClearDefaultWebsiteData(WEBKIT_WEBSITE_DATA_ALL, Reply{}); }

}  // namespace wkwv
